# @summary One backup job: its config file and the timer that runs backup-run
#
# Unset parameters take the defaults of the `backup` class. See
# /usr/local/bin/backup-run for what a run does.
#
# @param subvolume Absolute path of the subvolume to back up.
# @param include Paths relative to the subvolume; `.` is the whole subvolume.
# @param exclude tar exclude patterns.
# @param required Globs relative to the snapshot; each must match a non-empty
#   file, else the run fails.
# @param snapshot `btrfs` archives a read-only snapshot. `none` archives the live
#   subvolume (hosts without btrfs); post_command then runs after the archive
#   is made instead of after the snapshot.
# @param pre_command Runs before the snapshot; if it fails the job aborts.
#   May contain secrets: it only lives in the root-only job config.
# @param post_command Runs right after the snapshot, and always once pre_command
#   has started. A failure fails the run but not the archive.
# @param command_timeout Seconds each of pre_command and post_command may take.
# @param retention_days Recorded in the manifest; the bucket enforces it.
# @param on_calendar OnCalendar of the timer.
# @param randomized_delay_sec RandomizedDelaySec of the timer.
# @param gcs_bucket Bucket for this job instead of the class default.
# @param ensure `absent` removes the timer and the job config.
define backup::job (
  Stdlib::Absolutepath $subvolume,
  Array[String[1]] $include,
  Array[String[1]] $exclude = [],
  Array[String[1]] $required = [],
  Enum['btrfs', 'none'] $snapshot = 'btrfs',
  Optional[String[1]] $pre_command = undef,
  Optional[String[1]] $post_command = undef,
  Integer[1] $command_timeout = 300,
  Optional[Integer[1]] $retention_days = undef,
  Optional[String[1]] $on_calendar = undef,
  Optional[String[1]] $randomized_delay_sec = undef,
  Optional[String[1]] $gcs_bucket = undef,
  Enum['present', 'absent'] $ensure = 'present',
) {
  include backup

  if $title !~ /\A[a-z0-9][a-z0-9_.-]*\z/ {
    fail("backup::job[${title}]: the name must match [a-z0-9][a-z0-9_.-]*")
  }

  $config_file = "${backup::config_dir}/${title}.conf"
  $timer_name = "backup-${title}"

  if $ensure == 'present' {
    if $backup::age_recipients.empty {
      fail("backup::job[${title}]: backup::age_recipients is empty, the archives would be unreadable")
    }

    $bucket = pick_default($gcs_bucket, $backup::gcs_bucket, '')
    if !$bucket.empty and !$backup::gcs_bucket {
      fail("backup::job[${title}]: uploading needs backup::gcs_bucket set, it also installs the key")
    }

    file { $config_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => Sensitive(epp('backup/job.conf.epp', {
        host               => $facts['networking']['hostname'],
        subvolume          => $subvolume,
        include            => $include,
        exclude            => $exclude,
        required           => $required,
        snapshot           => $snapshot,
        pre_command        => pick_default($pre_command, ''),
        post_command       => pick_default($post_command, ''),
        command_timeout    => $command_timeout,
        retention_days     => pick($retention_days, $backup::retention_days),
        age_recipients     => $backup::age_recipients,
        outbox             => $backup::outbox,
        staging            => $backup::staging,
        outbox_keep_days   => $backup::outbox_keep_days,
        textfile_directory => $textfile_metrics::directory,
        gcs_bucket         => $bucket,
        gcs_key_file       => $backup::gcs_key_file,
        cloud_sdk_image    => $backup::cloud_sdk_image,
      })),
      require   => File[$backup::config_dir],
    }

    timer { $timer_name:
      description          => "Backup of ${title}",
      command              => "/usr/local/bin/backup-run ${title}",
      on_calendar          => pick($on_calendar, $backup::on_calendar),
      randomized_delay_sec => pick($randomized_delay_sec, $backup::randomized_delay_sec),
      require              => [
        Package['age', 'zstd', 'btrfs-progs'],
        File[$config_file, '/usr/local/bin/backup-run', $backup::outbox, $backup::staging],
        $bucket.empty ? { true => [], default => [File[$backup::gcs_key_file], Class['docker']] },
      ],
    }
  } else {
    timer { $timer_name:
      ensure      => absent,
      description => "Backup of ${title}",
      command     => "/usr/local/bin/backup-run ${title}",
    }

    file { $config_file:
      ensure  => absent,
      require => Timer[$timer_name],
    }
  }
}
