# @summary Encrypted full backups of btrfs subvolumes into an outbox, optionally uploaded to GCS
#
# One `backup::job` per backup. Each run writes a self-contained archive
# (tar | zstd | age) to the outbox, from where a puller can fetch it, and
# uploads it to a write-once GCS bucket when one is set. Only age *public* keys
# are on the host, so a compromised host can't read its backups.
#
# @example Jobs from hiera
#   backup::age_recipients:
#     - age1...
#   backup::jobs:
#     vault:
#       subvolume: /srv/vault
#       include: [data, conf]
#
# @param jobs `backup::job` resources by job name.
# @param age_recipients age public keys; every archive is readable by each of them.
# @param gcs_bucket Bucket to upload to. Without it nothing is uploaded and the
#   service-account key is not looked up.
# @param gcs_inventory Also list the bucket every 6 hours and export what it holds
#   (`backup::inventory`). Set it on one host only; needs `gcs_bucket`.
# @param outbox Where the archives are published. A puller copies from here.
# @param staging Where archives are built before they are published. Must be on
#   the filesystem of the outbox, outside it, so a puller never sees partial files.
# @param outbox_keep_days Archives older than this are deleted from the outbox.
# @param on_calendar Default OnCalendar of the jobs.
# @param randomized_delay_sec Default RandomizedDelaySec of the jobs.
# @param retention_days Default retention (recorded in the manifest, enforced by the bucket).
class backup (
  Hash[String[1], Hash] $jobs = {},
  Array[String[1]] $age_recipients = [],
  Optional[String[1]] $gcs_bucket = undef,
  Boolean $gcs_inventory = false,
  Stdlib::Absolutepath $outbox = '/var/backups/outbox',
  Stdlib::Absolutepath $staging = '/var/backups/staging',
  Integer[1] $outbox_keep_days = 3,
  String[1] $on_calendar = '*-*-* 02:00:00',
  String[1] $randomized_delay_sec = '2h',
  Integer[1] $retention_days = 90,
) {
  include textfile_metrics

  $config_dir = '/etc/backup'
  $gcs_key_file = "${config_dir}/gcs-key.json"
  $lib_dir = '/usr/local/lib/backup'
  $gcs_auth_lib = "${lib_dir}/gcs-auth.sh"

  package { ['age', 'zstd', 'btrfs-progs']:
    ensure => installed,
  }

  file { $config_dir:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0700',
  }

  file { dirname($outbox):
    ensure => directory,
    mode   => '0755',
  }

  file { [$outbox, $staging]:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0700',
  }

  file { $lib_dir:
    ensure => directory,
    mode   => '0755',
  }

  file { $gcs_auth_lib:
    ensure  => file,
    mode    => '0644',
    content => file('backup/gcs-auth.sh'),
  }

  file { '/usr/local/bin/backup-run':
    ensure  => file,
    mode    => '0755',
    content => file('backup/backup-run.sh'),
    require => File[$gcs_auth_lib],
  }

  if $gcs_bucket {
    file { $gcs_key_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      content   => Sensitive(lookup('vault::backup_gcs_key.value')),
      show_diff => false,
      require   => File[$config_dir],
    }
  }

  if $gcs_inventory {
    include backup::inventory
  }

  $jobs.each |$name, $params| {
    backup::job { $name:
      * => $params,
    }
  }
}
