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
auth_header_file=$stage_dir/gcs-auth-header
pre_started=false
post_done=false
post_failed=false

# Where the run is, for the metrics of a failed run. A step belongs to a phase,
# phases are timed: snapshot (pre_command, snapshot), archive (required check,
# tar | zstd | age, publish) and upload.
step=snapshot
phase=
phase_start=0
declare -A phase_seconds=()
upload_success=
upload_bytes=0

log() { echo "backup[$job]: $*" >&2; }

# Enters a step. Without a phase it only closes the current one.
begin() {
  local new_phase=${2:-}
  step=$1
  if [[ $new_phase != "$phase" ]]; then
    if [[ -n $phase ]]; then phase_seconds[$phase]=$((SECONDS - phase_start)); fi
    phase=$new_phase
    phase_start=$SECONDS
  fi
}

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

# Metrics files are replaced atomically, so node-exporter never reads half of one.
# The temporary name is unique, so runs of different jobs never share one.
write_metrics() {
  local file=$1 content=$2 tmp
  tmp=$(mktemp "$file.XXXXXX")
  printf '%s' "$content" >"$tmp"
  chmod 0644 "$tmp"
  mv -- "$tmp" "$file"
}

# The HELP text of a metric must be the same in every file, or node-exporter's
# textfile collector rejects the files.
declare -A metric_help=(
  [backup_last_run_timestamp_seconds]="Unix time of the last backup run, whatever its outcome"
  [backup_last_run_success]="1 if the last backup run succeeded, else 0"
  [backup_duration_seconds]="Seconds the last backup run spent in a phase"
  [backup_upload_success]="1 if the upload of the last backup run succeeded, else 0"
  [backup_upload_bytes]="Bytes the last backup run uploaded"
  [backup_last_failure_info]="1 with the step in which the last backup run failed; absent after a success"
  [backup_last_success_timestamp_seconds]="Unix time of the last successful backup run"
  [backup_size_bytes]="Size of the archive of the last successful backup run"
  [backup_files]="Number of files in the archive of the last successful backup run"
  [backup_last_archive_info]="1 with the archive of the last successful backup run"
  [backup_stored_bytes]="Bytes a run left in the target, one series per archive (sum over the retention for the bucket size)"
  [backup_retention_days]="Days the target keeps an archive of this job"
)

# Appends a sample to $content of the caller, after HELP and TYPE if it is the first
# sample of its metric. The labels are `host` and `service`, not `job`: the scrape
# doesn't honor labels, so a `job` label would be renamed to `exported_job`.
add_sample() {
  local name=$1 labels=$2 value=$3
  if [[ $content != *"# TYPE $name gauge"* ]]; then
    content+="# HELP $name ${metric_help[$name]}
# TYPE $name gauge
"
  fi
  content+="$name{host=\"$HOST\",service=\"$job\"${labels:+,$labels}} $value
"
}

# The metrics of the last run (any outcome) are in backup_run_<job>.prom, those of
# the last success in backup_success_<job>.prom, which a failed run leaves alone.
write_run_metrics() {
  local exit_code=$1 content='' success=0 name
  if ((exit_code == 0)); then success=1; fi
  add_sample backup_last_run_timestamp_seconds '' "$(date +%s)"
  add_sample backup_last_run_success '' "$success"
  add_sample backup_duration_seconds 'phase="total"' "$SECONDS"
  for name in snapshot archive upload; do
    if [[ -v phase_seconds[$name] ]]; then
      add_sample backup_duration_seconds "phase=\"$name\"" "${phase_seconds[$name]}"
    fi
  done
  if [[ -n $upload_success ]]; then
    add_sample backup_upload_success 'target="gcs"' "$upload_success"
    add_sample backup_upload_bytes 'target="gcs"' "$upload_bytes"
    add_sample backup_retention_days 'target="gcs"' "$RETENTION_DAYS"
    # Also after a failed upload: whatever arrived stays in the bucket until it expires
    if ((upload_bytes > 0)); then
      add_sample backup_stored_bytes "target=\"gcs\",file=\"$archive\"" "$upload_bytes"
    fi
  fi
  if ((exit_code != 0)); then
    add_sample backup_last_failure_info "step=\"$step\"" 1
  fi
  write_metrics "$TEXTFILE_DIR/backup_run_${job}.prom" "$content"
}

write_last_success_metrics() {
  local content=''
  add_sample backup_last_success_timestamp_seconds '' "$(date +%s)"
  add_sample backup_size_bytes '' "$size"
  add_sample backup_files '' "$files"
  add_sample backup_last_archive_info "file=\"$archive\",bucket=\"$GCS_BUCKET\"" 1
  write_metrics "$TEXTFILE_DIR/backup_success_${job}.prom" "$content"
}

# Without errexit a failing step doesn't skip the ones after it, the metrics of a
# failed run must still be written. The exit code stays the one of the run.
cleanup() {
  local exit_code=$?
  trap - EXIT
  set +eu
  if $pre_started; then run_post_command; fi
  if ((exit_code == 0)) && $post_failed; then
    exit_code=1
    step=post_command
  fi
  if ! delete_snapshot; then
    log "could not delete snapshot $snapshot_dir"
    if ((exit_code == 0)); then step=snapshot; fi
    exit_code=1
  fi
  rm -rf -- "$stage_dir"
  begin "$step"
  if ((exit_code == 0)); then write_last_success_metrics; fi
  write_run_metrics "$exit_code"
  exit "$exit_code"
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

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# Trades a JWT signed with the service-account key for an access token and leaves
# it in an `Authorization` header file for curl. Key, JWT and token only pass
# through files in the staging dir (removed by the trap) and shell builtins, never
# through the argument list or environment of another process.
gcs_authorize() {
  local private_key=$stage_dir/gcs-private-key.pem
  local token_request=$stage_dir/gcs-token-request token_response=$stage_dir/gcs-token-response
  local email token_uri claims unsigned signature token
  email=$(jq -er .client_email "$GCS_KEY_FILE") || return 1
  token_uri=$(jq -er .token_uri "$GCS_KEY_FILE") || return 1
  jq -er .private_key "$GCS_KEY_FILE" >"$private_key" || return 1
  claims=$(jq -nc --arg iss "$email" --arg aud "$token_uri" --argjson iat "$(date +%s)" \
    '{iss: $iss, scope: "https://www.googleapis.com/auth/devstorage.read_write", aud: $aud, iat: $iat, exp: ($iat + 3600)}') || return 1
  unsigned=$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | b64url).$(printf '%s' "$claims" | b64url)
  signature=$(printf '%s' "$unsigned" | openssl dgst -sha256 -sign "$private_key" | b64url) || return 1
  printf 'grant_type=urn%%3Aietf%%3Aparams%%3Aoauth%%3Agrant-type%%3Ajwt-bearer&assertion=%s.%s' \
    "$unsigned" "$signature" >"$token_request"
  curl --fail-with-body -sS --connect-timeout 30 --max-time 120 --retry 3 --retry-all-errors \
    -X POST --data @"$token_request" -o "$token_response" "$token_uri" || return 1
  token=$(jq -er .access_token "$token_response") || return 1
  printf 'Authorization: Bearer %s\n' "$token" >"$auth_header_file"
}

# Uploads with ifGenerationMatch=0, so an existing object is never replaced. Not
# retried: after a failed attempt the object may exist already. The md5Hash GCS
# returns must match the file. The archive goes first and the first failure stops
# the loop, so the checksum and manifest never arrive without the archive. This
# runs inside an `if`, where errexit is off, hence the explicit returns.
upload_to_gcs() {
  local file object expected actual response=$stage_dir/gcs-upload-response
  for file in "$@"; do
    # A token lasts an hour, an archive may take longer to upload
    gcs_authorize || { log "cannot get a GCS access token"; return 1; }
    object=$(jq -rn --arg name "$HOST/$job/$file" '$name | @uri') || return 1
    curl --fail-with-body -sS --connect-timeout 30 --speed-limit 1000 --speed-time 120 --max-time 21600 \
      -X POST -T "$dest_dir/$file" -H "@$auth_header_file" -H 'Content-Type: application/octet-stream' \
      -o "$response" \
      "https://storage.googleapis.com/upload/storage/v1/b/$GCS_BUCKET/o?uploadType=media&name=$object&ifGenerationMatch=0" \
      || { log "upload of $file failed: $(cat "$response" 2>/dev/null)"; return 1; }
    actual=$(jq -r '.md5Hash // empty' "$response") || return 1
    expected=$(openssl md5 -binary "$dest_dir/$file" | base64) || return 1
    [[ $actual == "$expected" ]] || { log "md5 of $file differs after upload: ${actual:-none}, expected $expected"; return 1; }
    upload_bytes=$((upload_bytes + $(stat -c %s -- "$dest_dir/$file")))
  done
}

# Two runs of a job at once would delete each other's snapshot
exec 9>"${BACKUP_LOCK_DIR:-/run/lock}/backup-${job}.lock"
flock -n 9 || { log "another run of this job is in progress"; exit 1; }
# The loser of the lock must not touch the metrics of the run that holds it.
# A signal would end the script with exit code 0 unless it is turned into 128 + N.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

# A snapshot left by a crashed run, and its half-written files
begin snapshot snapshot
delete_snapshot
rm -rf -- "$stage_dir"
mkdir -p "$stage_dir"

pre_started=true
if [[ -n $PRE_COMMAND ]]; then
  begin pre_command snapshot
  log "running pre_command"
  run_command "$PRE_COMMAND"
fi

if [[ $SNAPSHOT == btrfs ]]; then
  begin snapshot snapshot
  mkdir -p "$(dirname "$snapshot_dir")"
  btrfs subvolume snapshot -r "$SUBVOLUME" "$snapshot_dir" >/dev/null
  work_dir=$snapshot_dir
  # Services stopped by pre_command are back within seconds, not after the upload
  run_post_command
else
  work_dir=$SUBVOLUME
fi

begin required archive
check_required

begin archive archive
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
begin publish archive
mkdir -p "$dest_dir"
publish "$base.sha256"
publish "$base.json"
publish "$archive"
log "wrote $dest_dir/$archive ($size bytes, $files files)"

find "$dest_dir" -type f -mtime "+$OUTBOX_KEEP_DAYS" -delete

if [[ -n $GCS_BUCKET ]]; then
  begin upload upload
  upload_success=0
  if upload_to_gcs "$archive" "$base.sha256" "$base.json"; then
    upload_success=1
  else
    log "upload to gs://$GCS_BUCKET failed"
    exit 1
  fi
fi
