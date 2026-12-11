# shellcheck shell=bash disable=SC2154  # $work, $container and $image are set by restore-test
# Restore test of the trilium job: integrity check of the database, then the server on the
# restored data, PASS if its health check answers.

readonly trilium_port=18081
readonly trilium_url=http://127.0.0.1:$trilium_port

check() {
  local database=$work/document.db integrity notes
  [[ -s $database ]] || { echo "No document.db in the backup" >&2; return 1; }
  integrity=$(sqlite3 "$database" 'PRAGMA integrity_check;') || return 1
  echo "SQLite integrity_check: $integrity"
  [[ $integrity == ok ]] || return 1
  notes=$(sqlite3 "$database" 'SELECT count(*) FROM notes;') || return 1
  echo "Notes: $notes"
  [[ $notes -gt 0 ]] || { echo "The restored database has no notes" >&2; return 1; }

  # Without root in the container Trilium runs as the user it was started with and needs no
  # chown. keep-id makes that the user who owns the restored files.
  run_container --userns=keep-id --user "$(id -u):$(id -g)" -p "127.0.0.1:$trilium_port:8080" \
    -v "$work:/home/node/trilium-data" "$image" || return 1
  wait_until "Trilium to answer its health check" 60 curl -fs -o /dev/null "$trilium_url/api/health-check" || return 1
}

access_info() {
  echo "Trilium runs at $trilium_url: log in there in the browser."
}
