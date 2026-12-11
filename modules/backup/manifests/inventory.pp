# @summary Timer that lists the backup bucket and exports what it holds as metrics
#
# Included by `backup` with `backup::gcs_inventory: true`. Enable it on ONE host
# only: it lists the whole bucket, all hosts and services, and the metrics carry
# the `host` and `service` of the object names. It uses the key of the backup
# service account, which needs `roles/storage.objectViewer` on the bucket besides
# `objectCreator`. See /usr/local/bin/backup-gcs-inventory for the metrics.
class backup::inventory {
  include backup

  if !$backup::gcs_bucket {
    fail('backup::gcs_inventory needs backup::gcs_bucket set, it also installs the key')
  }

  file { '/usr/local/bin/backup-gcs-inventory':
    ensure  => file,
    mode    => '0755',
    content => file('backup/backup-gcs-inventory.sh'),
  }

  timer { 'backup-gcs-inventory':
    description          => 'Inventory of the backup bucket',
    command              => "/usr/local/bin/backup-gcs-inventory ${backup::gcs_bucket} ${backup::gcs_key_file} ${textfile_metrics::directory}",
    on_calendar          => '*-*-* 0/6:00:00',
    randomized_delay_sec => '10m',
    require              => [
      Package['jq'],
      File['/usr/local/bin/backup-gcs-inventory', $backup::gcs_auth_lib, $backup::gcs_key_file],
    ],
  }
}
