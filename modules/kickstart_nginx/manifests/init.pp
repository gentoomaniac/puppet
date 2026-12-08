# Class: kickstart_nginx
#
# @param labels
#   Traefik labels of the nginx container.
# @param image
#   nginx image, a floating minor tag of mainline (what the untagged `nginx` was).
class kickstart_nginx (
  $labels = [],
  String $image = 'nginx:1.31',
) {

  btrfs::subvolume { '/srv/ksnginx':
    ensure => present,
  }

  file { '/srv/ksnginx':
    ensure  => directory,
    source  => 'puppet:///modules/kickstart_nginx/data',
    recurse => 'true',
    require => Btrfs::Subvolume['/srv/ksnginx'],
    notify  => Docker::Run['ksnginx'],
  }

  container_metrics::expected { 'ksnginx': }

  docker::run { 'ksnginx':
    service_provider => 'systemd',
    image            => $image,
    expose           => ['80/tcp'],
    net              => ['web'],
    labels           => $labels,
    pull_on_start    => true,
    extra_parameters => ['--restart=unless-stopped'],
    volumes          => ['/srv/ksnginx:/usr/share/nginx/html:ro'],
    require          => [Class['docker'], File['/srv/ksnginx']],
  }
}
