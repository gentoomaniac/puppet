# Class: pixel_tracker
#
# The files of the pixel-tracker container (which hiera/roles/dmz.yaml declares): its config
# with the sites, and the directory of the geo database. Nothing here needs a backup; the
# container is stateless and the config is rendered from Hiera.
#
# @param sites
#   The tracked sites; see config.example.yaml of github.com/gentoomaniac/pixel-tracker. The
#   keys are checked here because a config the tracker refuses to start with would put the
#   container in a restart loop.
class pixel_tracker (
  Array[Struct[{
    slug                      => String[1],
    id                        => Pattern[/\A[a-z2-7]{12}\z/],
    Optional[name]            => String[1],
    Optional[allowed_hosts]   => Array[String[1]],
    Optional[exclusions]      => Array[String[1]],
    Optional[enabled]         => Boolean,
    Optional[require_referer] => Boolean,
    Optional[count_bots]      => Boolean,
    Optional[respect_dnt]     => Boolean,
  }]] $sites = [],
) {
  $base_dir = '/srv/pixel-tracker'
  $geoip_dir = "${base_dir}/geoip"

  btrfs::subvolume { $base_dir:
    ensure => present,
  }

  # The container runs as 65534 and only reads these files, so root owns them and they are
  # world readable.
  file { $geoip_dir:
    ensure  => directory,
    mode    => '0755',
    require => Btrfs::Subvolume[$base_dir],
  }

  $update_geoip = '/usr/local/bin/update-pixel-tracker-geoip'

  file { $update_geoip:
    ensure => file,
    mode   => '0755',
    source => 'puppet:///modules/pixel_tracker/update-pixel-tracker-geoip',
  }

  # The tracker starts without the database and picks it up when it appears, so there is no
  # ordering with the container.
  exec { 'download geoip database':
    command => "${update_geoip} ${geoip_dir}",
    creates => "${geoip_dir}/dbip-country-lite.mmdb",
    path    => ['/usr/local/bin', '/usr/bin', '/bin'],
    require => [File[$update_geoip], File[$geoip_dir]],
  }

  # DB-IP publishes monthly, on a day that varies. A run on the 1st would fall back to the previous
  # month's file and keep it for a month, so run weekly instead of monthly.
  timer { 'pixel-tracker-geoip':
    description          => 'Download the DB-IP country database for pixel-tracker',
    command              => "${update_geoip} ${geoip_dir}",
    on_calendar          => 'weekly',
    randomized_delay_sec => '1d',
    after                => ['network-online.target'],
    wants                => ['network-online.target'],
    require              => [File[$update_geoip], File[$geoip_dir]],
  }

  file { "${base_dir}/config.yaml":
    ensure  => file,
    mode    => '0644',
    content => stdlib::to_yaml({
      'public_listen'   => ':8080',
      'admin_listen'    => ':8081',
      'geoip_database'  => '/data/dbip-country-lite.mmdb',
      # Traefik reaches the container from a Docker network
      'trusted_proxies' => [lookup('homelab::container_ranges')],
      'sites'           => $sites,
    }),
    require => Btrfs::Subvolume[$base_dir],
    # the tracker reads its config only at startup
    notify  => Docker::Run['pixel-tracker'],
  }
}
