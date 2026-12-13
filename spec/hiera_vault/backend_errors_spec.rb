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

  it "reads one path per level with the repo's hiera.yaml options, up to the level that has it" do
    level = YAML.safe_load_file(File.expand_path('../../hiera.yaml', __dir__))['hierarchy'].first
    repo_options = level['options'].merge('token' => 'fake-token')
    allow(context).to receive(:interpolate) do |path|
      path.gsub('%{facts.networking.fqdn}', 'host.example.test').gsub('%{facts.role}', 'web')
    end
    Vault::Client.reads = { 'puppet/data/role/web/foo' => secret }
    Vault::Client.paths_read = []

    expect(function.lookup_key('vault::foo', repo_options, context)).to include('value' => 'fake-secret-value')
    expect(Vault::Client.paths_read).to eq(['puppet/data/fqdn/host.example.test/foo', 'puppet/data/role/web/foo'])
  end

  it 'reads no path outside the hierarchy for a key that starts with a level name' do
    level = YAML.safe_load_file(File.expand_path('../../hiera.yaml', __dir__))['hierarchy'].first
    repo_options = level['options'].merge('token' => 'fake-token')
    allow(context).to receive(:interpolate) do |path|
      path.gsub('%{facts.networking.fqdn}', 'host.example.test').gsub('%{facts.role}', 'web')
    end
    Vault::Client.reads = { 'puppet/data/common_token' => secret }
    Vault::Client.paths_read = []

    expect(thrown_not_found? { function.lookup_key('vault::common_token', repo_options, context) }).to be(true)
    expect(Vault::Client.paths_read).to eq(
      ['puppet/data/fqdn/host.example.test/common_token', 'puppet/data/role/web/common_token',
       'puppet/data/common/common_token'],
    )
  end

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
