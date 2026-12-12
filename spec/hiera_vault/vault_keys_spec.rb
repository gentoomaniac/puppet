require_relative 'hiera_lookup_context'

# Keys of the form vault::<name>.<field> are looked up in a namespace (module) `vault`.
RSpec.describe 'vault:: hiera keys' do
  include_context 'with hiera data'

  let(:hiera_yaml) do
    <<~YAML
      vault::foo: { value: fake-value, username: fake-user }
      config: "u=%{lookup('vault::foo.username')} p=%{lookup('vault::foo.value')}"
    YAML
  end

  it 'has no module or class named vault that could claim the namespace' do
    repo = File.expand_path('../..', __dir__)
    expect(Dir[File.join(repo, 'modules', 'vault')]).to be_empty
    expect(Dir['**/*.pp', base: File.join(repo, 'manifests')].grep(/vault/)).to be_empty
  end

  it 'digs into the secret behind a :: qualified root key' do
    expect(lookup('vault::foo.username')).to eq('fake-user')
    expect(lookup('vault::foo')).to eq('value' => 'fake-value', 'username' => 'fake-user')
  end

  it 'digs in an interpolation' do
    expect(lookup('config')).to eq('u=fake-user p=fake-value')
  end

  it 'passes the root key, without the field, to the backend' do
    expect(Puppet::Pops::Lookup::LookupKey.new('vault::foo.username').root_key).to eq('vault::foo')
  end
end
