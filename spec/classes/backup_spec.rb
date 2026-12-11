require 'spec_helper'

# The class is in no role yet, so it is compiled on its own here. The facts are
# those of spec/hosts/catalog_spec.rb, as site.pp still compiles the base profile.

describe 'backup' do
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
  let(:recipients) { ['age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'] }
  let(:jobs) do
    { 'vault' => { 'subvolume' => '/srv/vault', 'include' => %w[data conf], 'pre_command' => "echo it's a secret" } }
  end

  context 'with a job and no bucket' do
    let(:params) { { 'jobs' => jobs, 'age_recipients' => recipients } }

    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_timer('backup-vault').with_command('/usr/local/bin/backup-run vault') }
    it { is_expected.not_to contain_file('/etc/backup/gcs-key.json') }
    it { is_expected.to contain_file('/usr/local/bin/backup-run').that_requires('File[/usr/local/lib/backup/gcs-auth.sh]') }

    it 'writes the job config root-only and shell-quoted' do
      is_expected.to contain_file('/etc/backup/vault.conf')
        .with(mode: '0600', show_diff: false)
        .with_content(sensitive(%r{^INCLUDE=\(data conf\)$}))
        .with_content(sensitive(%r{^PRE_COMMAND=echo\\ it\\'s\\ a\\ secret$}))
    end
  end

  context 'with a bucket' do
    let(:params) { { 'jobs' => jobs, 'age_recipients' => recipients, 'gcs_bucket' => 'backups' } }

    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_file('/etc/backup/gcs-key.json').with(mode: '0600', show_diff: false) }
    it { is_expected.to contain_file('/etc/backup/vault.conf').with_content(sensitive(%r{^GCS_BUCKET=backups$})) }
  end

  context 'with a job of its own bucket and no class bucket' do
    let(:jobs) { { 'vault' => { 'subvolume' => '/srv/vault', 'include' => ['.'], 'gcs_bucket' => 'other' } } }
    let(:params) { { 'jobs' => jobs, 'age_recipients' => recipients } }

    it { is_expected.to compile.and_raise_error(%r{needs backup::gcs_bucket}) }
  end

  context 'with the bucket inventory' do
    let(:params) { { 'gcs_bucket' => 'backups', 'gcs_inventory' => true } }

    it { is_expected.to compile.with_all_deps }
    it do
      is_expected.to contain_timer('backup-gcs-inventory').with_command(
        '/usr/local/bin/backup-gcs-inventory backups /etc/backup/gcs-key.json /var/lib/node_exporter/textfile',
      )
    end
  end

  context 'with the bucket inventory and no bucket' do
    let(:params) { { 'gcs_inventory' => true } }

    it { is_expected.to compile.and_raise_error(%r{gcs_inventory needs backup::gcs_bucket}) }
  end

  context 'without the bucket inventory' do
    let(:params) { { 'gcs_bucket' => 'backups' } }

    it { is_expected.not_to contain_timer('backup-gcs-inventory') }
  end

  context 'with an absent job' do
    let(:jobs) { { 'vault' => { 'subvolume' => '/srv/vault', 'include' => ['.'], 'ensure' => 'absent' } } }
    let(:params) { { 'jobs' => jobs } }

    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_timer('backup-vault').with_ensure('absent') }
    it { is_expected.to contain_file('/etc/backup/vault.conf').with_ensure('absent') }
  end

  context 'with an invalid job name' do
    let(:jobs) { { 'Bad Name' => { 'subvolume' => '/srv/vault', 'include' => ['.'] } } }
    let(:params) { { 'jobs' => jobs, 'age_recipients' => recipients } }

    it { is_expected.to compile.and_raise_error(%r{the name must match}) }
  end

  context 'with a job and no age recipients' do
    let(:params) { { 'jobs' => jobs, 'age_recipients' => [] } }

    it { is_expected.to compile.and_raise_error(%r{age_recipients is empty}) }
  end

  context 'without jobs and recipients' do
    it { is_expected.to compile.with_all_deps }
  end
end
