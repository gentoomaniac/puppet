# Class: coredns
#
# @param image
#   CoreDNS image; coredns publishes only exact versions, no floating minor tags.
class coredns (
  String $image = 'coredns/coredns:1.15.0',
) {
  btrfs::subvolume { '/srv/coredns':
    ensure => present,
  }
  file { '/srv/coredns/Corefile':
    ensure  => file,
    source  => 'puppet:///modules/coredns/Corefile',
    require => Btrfs::Subvolume['/srv/coredns'],
  }

  # Forgejo on sto-dev-a1 (anonymous HTTPS); dnsdata changes go to GitHub as well. A failed
  # fetch fails the Puppet run but keeps the current checkout, so DNS keeps serving.
  $dnsdata_source = 'https://git.srv.gentoomaniac.net/marco/dnsdata.git'
  $dnsdata = '/srv/coredns/dnsdata'

  # vcsrepo treats a checkout whose origin differs from `source` as a foreign repo and only
  # replaces it with force (rm -rf + clone), so point an existing checkout at the new source
  exec { 'dnsdata origin url':
    command  => "git -C ${dnsdata} remote set-url origin ${dnsdata_source}",
    onlyif   => "test -d ${dnsdata}/.git",
    unless   => "test \"$(git -C ${dnsdata} config --get remote.origin.url)\" = ${dnsdata_source}",
    path     => ['/usr/bin', '/bin'],
    provider => shell,
    before   => Vcsrepo[$dnsdata],
  }

  vcsrepo { $dnsdata:
    ensure   => latest,
    provider => git,
    source   => $dnsdata_source,
    revision => 'master',
    require  => Btrfs::Subvolume['/srv/coredns'],
    notify   => Docker::Run['coredns'],
  }

  container_metrics::expected { 'coredns': }

  docker::run { 'coredns':
    service_provider => 'systemd',
    image            => $image,
    ports            => ['53:53', '53:53/udp', '9153:9153/tcp'],
    command          => '-conf /data/Corefile',
    dns              => ['8.8.8.8', '8.8.4.4'],
    pull_on_start    => true,
    extra_parameters => ['--restart=unless-stopped'],
    volumes          => ['/srv/coredns:/data'],
    require          => [File['/srv/coredns/Corefile'],Vcsrepo['/srv/coredns/dnsdata']],
  }
}
