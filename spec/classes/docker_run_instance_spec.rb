require 'spec_helper'

# hiera turns a secret it cannot read into an empty string; the class must stop the run then.
describe 'docker::run_instance' do
  let(:node) { 'sto-test-a1.example.net' }
  let(:facts) do
    {
      'networking' => { 'hostname' => 'sto-test-a1', 'fqdn' => node },
      'kernel' => 'Linux',
      'os' => { 'family' => 'Archlinux', 'name' => 'Archlinux',
                'release' => { 'major' => 'rolling', 'full' => 'rolling' },
                'architecture' => 'x86_64', 'hardware' => 'x86_64' },
      'osfamily' => 'Archlinux',
      'operatingsystem' => 'Archlinux',
      'architecture' => 'x86_64',
      'puppet_branch' => 'master',
      'puppet_package' => 'openvox',
      'systemd' => true,
    }
  end
  let(:pre_condition) { 'include docker' }

  context 'with an empty password' do
    let(:params) { { 'instance' => { 'app' => { 'service_provider' => 'systemd', 'image' => 'app:1', 'env' => ['USER=app', 'DB_PASSWORD='] } } } }

    it { is_expected.to compile.and_raise_error(%r{app has empty variables: DB_PASSWORD}) }
  end

  context 'with a password' do
    let(:params) { { 'instance' => { 'app' => { 'service_provider' => 'systemd', 'image' => 'app:1', 'env' => ['DB_PASSWORD=x', 'OTHER='] } } } }

    it { is_expected.to compile }
    it { is_expected.to contain_docker__run('app') }
  end

  context 'with an absent container' do
    let(:params) { { 'instance' => { 'app' => { 'ensure' => 'absent', 'service_provider' => 'systemd', 'image' => 'app:1', 'env' => ['DB_PASSWORD='] } } } }

    it { is_expected.to compile }
  end
end
