require 'spec_helper'

# Facts as in spec/hosts/catalog_spec.rb, as site.pp still compiles the base profile.
describe 'hostbase::qemu_guest_agent' do
  let(:node) { 'sto-test-a1.example.net' }
  let(:base_facts) do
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

  context 'on a Proxmox VM' do
    let(:facts) { base_facts.merge('virtual' => 'kvm') }

    it { is_expected.to contain_package('qemu-guest-agent').with_ensure('installed') }

    # started by the package's udev rule, which the first install replays
    it { is_expected.to contain_exec('start qemu-guest-agent via udev').that_subscribes_to('Package[qemu-guest-agent]') }
    it { is_expected.not_to contain_service('qemu-guest-agent') }
  end

  context 'on bare metal' do
    let(:facts) { base_facts.merge('virtual' => 'physical') }

    it { is_expected.not_to contain_package('qemu-guest-agent') }
    it { is_expected.not_to contain_exec('start qemu-guest-agent via udev') }
  end
end
