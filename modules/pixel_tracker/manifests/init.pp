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
    require => Btrfs::Subvolume[$base_dir],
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
  }
}
