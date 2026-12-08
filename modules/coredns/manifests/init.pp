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

  vcsrepo { '/srv/coredns/dnsdata':
    ensure   => latest,
    provider => git,
    source   => 'https://github.com/gentoomaniac/dnsdata.git',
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
