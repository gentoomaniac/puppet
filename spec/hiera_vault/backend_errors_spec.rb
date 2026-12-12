require 'spec_helper'

# The backend with a fake Vault client: a secret that can't be read must raise, never read as absent.
$LOAD_PATH.unshift(File.join(__dir__, 'fake_gems'))

function_class = Class.new { def self.dispatch(*); end }
real_create_function = Puppet::Functions.method(:create_function)
Puppet::Functions.define_singleton_method(:create_function) { |_name, &body| function_class.class_eval(&body) }
begin
  load File.expand_path('../../modules/hiera_vault/lib/puppet/functions/hiera_vault.rb', __dir__)
ensure
  Puppet::Functions.define_singleton_method(:create_function, real_create_function)
end

RSpec.describe 'hiera_vault backend' do
  let(:function) { function_class.new }
  let(:options) do
    {
      'token' => 'fake-token',
      'confine_to_keys' => ['^vault::.*'],
      'strip_from_keys' => ['^vault::'],
      'mounts' => { 'puppet' => ['common'] },
    }
  end
  let(:context) do
    ctx = double('Puppet::LookupContext', explain: nil)
    allow(ctx).to receive(:interpolate) { |path| path }
    allow(ctx).to receive(:not_found) { throw :no_such_key }
    ctx
  end
  # Candidate paths for the key `foo`: two kv v2 guesses, then kv v1
  let(:v2_path) { 'puppet/common/data/foo' }
  let(:v1_path) { 'puppet/common/foo' }
  let(:secret) { Vault::Secret.new({ data: { value: 'fake-secret-value', user: 'fake-user' } }) }

  def read(key = 'vault::foo')
    function.lookup_key(key, options, context)
  end

  def thrown_not_found?
    thrown = true
    catch(:no_such_key) do
      yield
      thrown = false
    end
    thrown
  end

  before { Vault::Client.reads = {} }

  it 'returns the whole secret, read under the name without the vault:: prefix' do
    Vault::Client.reads = { v2_path => secret }
    expect(read).to eq('value' => 'fake-secret-value', 'user' => 'fake-user')
  end

  it 'is not found when no path has the secret (404s are only nil or skipped candidates)' do
    Vault::Client.reads = { v2_path => Vault::HTTPError.new(404, ['no handler']) }
    expect(thrown_not_found? { read }).to be(true)
  end

  it 'moves on after a 404 on one candidate path' do
    Vault::Client.reads = { v2_path => Vault::HTTPError.new(404), v1_path => Vault::Secret.new({ value: 'fake-v1' }) }
    expect(read).to eq('value' => 'fake-v1')
  end

  it 'raises on a connection error, naming the key and path but no value' do
    Vault::Client.reads = { v2_path => Vault::HTTPConnectionError.new('connection refused') }
    expect { read }.to raise_error(Puppet::DataBinding::LookupError, %r{'foo' at #{v2_path}.*connection refused})
  end

  it 'raises on a server error' do
    Vault::Client.reads = { v2_path => Vault::HTTPError.new(503, ['unavailable']) }
    expect { read }.to raise_error(Puppet::DataBinding::LookupError, /'foo' at #{v2_path}: HTTP 503/)
  end

  it 'raises on permission denied when no other path has the secret' do
    Vault::Client.reads = { v2_path => Vault::HTTPError.new(403, ['permission denied']) }
    expect { read }.to raise_error(Puppet::DataBinding::LookupError, %r{'foo'.*#{v2_path}: HTTP 403 permission denied})
  end

  it 'ignores permission denied on a guessed path when another path has the secret' do
    Vault::Client.reads = { v1_path => Vault::HTTPError.new(403, ['permission denied']), v2_path => secret }
    expect(read).to include('value' => 'fake-secret-value')
  end

  it 'does not look at keys outside confine_to_keys' do
    expect(thrown_not_found? { read('other_key') }).to be(true)
  end
end
