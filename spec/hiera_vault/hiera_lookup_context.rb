require 'spec_helper'
require 'tmpdir'

# Plain yaml data (`hiera_yaml`, a string) as the only hiera level, and `lookup(key)` that
# resolves a key the way the lookup() function does.
RSpec.shared_context 'with hiera data' do
  around do |example|
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'common.yaml'), hiera_yaml)
      File.write(File.join(dir, 'hiera.yaml'), <<~YAML)
        version: 5
        defaults: { datadir: #{dir}, data_hash: yaml_data }
        hierarchy: [ { name: all, path: common.yaml } ]
      YAML
      Puppet[:hiera_config] = File.join(dir, 'hiera.yaml')
      example.run
    end
  end

  def lookup(key)
    scope = Puppet::Parser::Compiler.new(Puppet::Node.new('test.example')).topscope
    Puppet::Pops::Lookup.lookup(key, nil, nil, false, nil, Puppet::Pops::Lookup::Invocation.new(scope))
  end
end
