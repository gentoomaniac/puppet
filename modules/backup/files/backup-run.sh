#!/bin/bash
# Full backup of one job: snapshot, tar | zstd | age into the outbox, optional
# GCS upload, metrics. Usage: backup-run <job>
# The job's settings come from /etc/backup/<job>.conf (BACKUP_CONFIG overrides
# the path), which Puppet writes root-only because pre_command may hold secrets.
# BACKUP_LOCK_DIR overrides /run/lock, for tests.
set -euo pipefail
umask 077

job=${1:?usage: backup-run <job>}
config=${BACKUP_CONFIG:-/etc/backup/${job}.conf}
# shellcheck source=/dev/null
source "$config"

snapshot_dir=$(dirname "$SUBVOLUME")/.backup-snapshots/$job
dest_dir=$OUTBOX/$HOST/$job
stage_dir=$STAGING/$job
pre_started=false
post_done=false
post_failed=false

log() { echo "backup[$job]: $*" >&2; }

# The command goes through the environment, not the argument list, so that a
# password in it isn't shown by ps. The lock (fd 9) is closed for the command, so
# a process it leaves running in the background doesn't hold the lock.
run_command() {
  BACKUP_COMMAND=$1 timeout --kill-after=10 "$COMMAND_TIMEOUT" bash -e -o pipefail -c 'eval "$BACKUP_COMMAND"' 9>&-
}

run_post_command() {
  $post_done && return 0
  post_done=true
  [[ -n $POST_COMMAND ]] || return 0
  log "running post_command"
  run_command "$POST_COMMAND" || { log "post_command failed"; post_failed=true; }
}

delete_snapshot() {
  [[ $SNAPSHOT == btrfs && -e $snapshot_dir ]] || return 0
  btrfs subvolume delete "$snapshot_dir" >/dev/null
}

cleanup() {
  local exit_code=$?
  trap - EXIT
  if $pre_started; then run_post_command; fi
  delete_snapshot || { log "could not delete snapshot $snapshot_dir"; exit_code=1; }
  rm -rf -- "$stage_dir"
  exit "$exit_code"
}

# Metrics files are replaced atomically, so node-exporter never reads half of one.
write_metrics() {
  local file=$1 content=$2
  printf '%s' "$content" >"${file}.tmp"
  chmod 0644 "${file}.tmp"
  mv -- "${file}.tmp" "$file"
}

check_required() {
  local glob file found
  for glob in "${REQUIRED[@]}"; do
    found=false
    while IFS= read -r file; do
      if [[ -f $work_dir/$file && -s $work_dir/$file ]]; then found=true; break; fi
    done < <(cd "$work_dir" && compgen -G "$glob" || true)
    $found || { log "required path matches no non-empty file: $glob"; return 1; }
  done
}

# Hard link instead of mv: it fails when the name exists, so nothing is overwritten.
publish() {
  local file=$1
  ln -- "$stage_dir/$file" "$dest_dir/$file" || { log "cannot publish $dest_dir/$file"; return 1; }
}

# Every object gets its full name, so gcloud doesn't resolve a bucket "directory".
# This runs inside an `if`, where errexit is off, hence the explicit returns.
# The first failure stops it, so the checksum and manifest never arrive without
# the archive.
upload_to_gcs() {
  local file
  for file in "$@"; do
    docker run --rm \
      -e CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE=/key.json \
      -e CLOUDSDK_STORAGE_PARALLEL_COMPOSITE_UPLOAD_ENABLED=False \
      -v "$GCS_KEY_FILE:/key.json:ro" \
      -v "$dest_dir:/upload:ro" \
      "$CLOUD_SDK_IMAGE" \
      gcloud storage cp --if-generation-match=0 "/upload/$file" "gs://$GCS_BUCKET/$HOST/$job/$file" || return 1
  done
}

# Two runs of a job at once would delete each other's snapshot
exec 9>"${BACKUP_LOCK_DIR:-/run/lock}/backup-${job}.lock"
flock -n 9 || { log "another run of this job is in progress"; exit 1; }
trap cleanup EXIT

# A snapshot left by a crashed run, and its half-written files
delete_snapshot
rm -rf -- "$stage_dir"
mkdir -p "$stage_dir"

pre_started=true
if [[ -n $PRE_COMMAND ]]; then
  log "running pre_command"
  run_command "$PRE_COMMAND"
fi

if [[ $SNAPSHOT == btrfs ]]; then
  mkdir -p "$(dirname "$snapshot_dir")"
  btrfs subvolume snapshot -r "$SUBVOLUME" "$snapshot_dir" >/dev/null
  work_dir=$snapshot_dir
  # Services stopped by pre_command are back within seconds, not after the upload
  run_post_command
else
  work_dir=$SUBVOLUME
fi

check_required

timestamp=$(date -u +%Y%m%dT%H%M%SZ)
base=$job-$timestamp
archive=$base.tar.zst.age

age_args=()
for recipient in "${RECIPIENTS[@]}"; do age_args+=(-r "$recipient"); done
tar_args=()
for pattern in "${EXCLUDE[@]}"; do tar_args+=("--exclude=$pattern"); done

log "archiving ${INCLUDE[*]} from $work_dir"
# pipefail makes a failing tar fail the job
tar --create --verbose --file=- --index-file="$stage_dir/index" -C "$work_dir" "${tar_args[@]}" -- "${INCLUDE[@]}" \
  | zstd -q \
  | age "${age_args[@]}" >"$stage_dir/$archive"

# Without a snapshot the live files must stay quiet until tar is done
run_post_command
delete_snapshot

size=$(stat -c %s -- "$stage_dir/$archive")
files=$(awk '!/\/$/ { n++ } END { print n + 0 }' "$stage_dir/index")
(cd "$stage_dir" && sha256sum -- "$archive" >"$base.sha256")
checksum=$(cut -d' ' -f1 "$stage_dir/$base.sha256")
cat >"$stage_dir/$base.json" <<JSON
{"host": "$HOST", "job": "$job", "timestamp": "$timestamp", "size": $size, "sha256": "$checksum", "retention_days": $RETENTION_DAYS, "files": $files}
JSON

# The archive goes last, it is what a puller looks for
mkdir -p "$dest_dir"
publish "$base.sha256"
publish "$base.json"
publish "$archive"
log "wrote $dest_dir/$archive ($size bytes, $files files)"

upload_ok=true
if [[ -n $GCS_BUCKET ]]; then
  if upload_to_gcs "$archive" "$base.sha256" "$base.json"; then
    gcs_success=1
  else
    log "upload to gs://$GCS_BUCKET failed"
    gcs_success=0
    upload_ok=false
  fi
  write_metrics "$TEXTFILE_DIR/backup_${job}_gcs.prom" "backup_gcs_upload_success{job=\"$job\"} $gcs_success
"
fi

find "$dest_dir" -type f -mtime "+$OUTBOX_KEEP_DAYS" -delete

if $post_failed || ! $upload_ok; then
  exit 1
fi

write_metrics "$TEXTFILE_DIR/backup_${job}.prom" "backup_last_success_timestamp_seconds{job=\"$job\"} $(date +%s)
backup_size_bytes{job=\"$job\"} $size
backup_files{job=\"$job\"} $files
"
