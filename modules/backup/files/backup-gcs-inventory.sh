#!/bin/bash
# Lists the backup bucket (all hosts, all services) and writes what it holds as
# textfile metrics. Usage: backup-gcs-inventory <bucket> <key file> <textfile dir>
# BACKUP_LIB_DIR overrides /usr/local/lib/backup, for tests.
#
# Objects are named <host>/<service>/<file>. Anything else (fewer path parts) is
# counted under host="" and service="", so nothing the bucket holds goes missing.
#
# A failed run exports no object metrics and only backup_gcs_inventory_success 0
# (and the time of the last good run), so a dashboard never shows old numbers as
# current. Each run replaces the whole file atomically.
set -euo pipefail
umask 077

bucket=${1:?usage: backup-gcs-inventory <bucket> <key file> <textfile dir>}
key_file=${2:?usage: backup-gcs-inventory <bucket> <key file> <textfile dir>}
textfile_dir=${3:?usage: backup-gcs-inventory <bucket> <key file> <textfile dir>}

# shellcheck source=modules/backup/files/gcs-auth.sh
source "${BACKUP_LIB_DIR:-/usr/local/lib/backup}/gcs-auth.sh"

readonly GCS_READ_SCOPE=https://www.googleapis.com/auth/devstorage.read_only
readonly PAGE_SIZE=1000 # objects per listing request, the API maximum

metrics_file=$textfile_dir/backup_gcs_inventory.prom
work_dir=$(mktemp -d)
auth_header_file=$work_dir/auth-header
objects_file=$work_dir/objects.prom
trap 'rm -rf -- "$work_dir"' EXIT

log() { echo "backup-gcs-inventory: $*" >&2; }

# Writes every page of the listing to $work_dir/page-<n>.json. Runs inside an
# `if`, where errexit is off, hence the explicit returns.
list_bucket() {
  local page=0 page_file page_token=''
  local -a query
  while :; do
    page=$((page + 1))
    page_file=$work_dir/page-$page.json
    query=(--data-urlencode 'fields=nextPageToken,items(name,size,storageClass,timeCreated)'
      --data-urlencode "maxResults=$PAGE_SIZE")
    if [[ -n $page_token ]]; then query+=(--data-urlencode "pageToken=$page_token"); fi
    curl --fail-with-body -sS --connect-timeout 30 --max-time 120 --retry 3 --retry-all-errors \
      -G -H "@$auth_header_file" "${query[@]}" -o "$page_file" \
      "https://storage.googleapis.com/storage/v1/b/$bucket/o" || return 1
    page_token=$(jq -r '.nextPageToken // empty' "$page_file") || return 1
    if [[ -z $page_token ]]; then return 0; fi
  done
}

# Reads the pages as one array and prints the metrics. A Prometheus label value
# escapes backslash, quote and newline; object names are not under our control.
read -r -d '' aggregate <<'JQ' || true
def esc: gsub("\\\\"; "\\\\") | gsub("\""; "\\\"") | gsub("\n"; "\\n");
def labels: to_entries | map("\(.key)=\"\(.value | esc)\"") | join(",");
def metric($name; $help; $samples):
  if $samples == [] then empty
  else "# HELP \($name) \($help)", "# TYPE \($name) gauge",
       ($samples[] | "\($name){\(.labels | labels)} \(.value)")
  end;

[.[] | (.items // [])[]
  | (.name | split("/")) as $parts
  | (if ($parts | length) >= 3 then {host: $parts[0], service: $parts[1]}
     else {host: "", service: ""} end)
    + {size: (.size | tonumber),
       storage_class: .storageClass,
       created: (.timeCreated | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)}
] as $objects
| ($objects | group_by([.host, .service, .storage_class]) | map({
    labels: {host: .[0].host, service: .[0].service, storage_class: .[0].storage_class},
    bytes: (map(.size) | add),
    objects: length})) as $by_class
| ($objects | group_by([.host, .service]) | map({
    labels: {host: .[0].host, service: .[0].service},
    oldest: (map(.created) | min),
    newest: (map(.created) | max)})) as $by_service
| metric("backup_gcs_bytes"; "Bytes stored in the bucket";
    $by_class | map({labels, value: .bytes})),
  metric("backup_gcs_objects"; "Objects stored in the bucket";
    $by_class | map({labels, value: .objects})),
  metric("backup_gcs_oldest_timestamp_seconds"; "Creation time of the oldest object";
    $by_service | map({labels, value: .oldest})),
  metric("backup_gcs_newest_timestamp_seconds"; "Creation time of the newest object";
    $by_service | map({labels, value: .newest}))
JQ

write_metrics() {
  local tmp
  tmp=$(mktemp "$metrics_file.XXXXXX")
  cat >"$tmp"
  chmod 0644 "$tmp"
  mv -- "$tmp" "$metrics_file"
}

if gcs_authorize "$GCS_READ_SCOPE" "$key_file" "$work_dir" "$auth_header_file" \
  && list_bucket \
  && jq -rs "$aggregate" "$work_dir"/page-*.json >"$objects_file"; then
  success=1
  last_success=$(date +%s)
else
  log "listing gs://$bucket failed, exporting no object metrics"
  success=0
  : >"$objects_file"
  # The time of the last good run survives a failure
  last_success=$(sed -n 's/^backup_gcs_inventory_timestamp_seconds \(.*\)/\1/p' "$metrics_file" 2>/dev/null || true)
fi

{
  cat "$objects_file"
  echo "# HELP backup_gcs_inventory_success 1 if the last listing of the bucket succeeded, else 0"
  echo "# TYPE backup_gcs_inventory_success gauge"
  echo "backup_gcs_inventory_success $success"
  if [[ -n $last_success ]]; then
    echo "# HELP backup_gcs_inventory_timestamp_seconds Unix time of the last successful listing of the bucket"
    echo "# TYPE backup_gcs_inventory_timestamp_seconds gauge"
    echo "backup_gcs_inventory_timestamp_seconds $last_success"
  fi
} | write_metrics

exit $((1 - success))
