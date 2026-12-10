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
