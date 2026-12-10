# shellcheck shell=bash disable=SC2154  # $work, $container and $image are set by restore-test
# Restore test of the vaultwarden job: integrity check of the database, then the
# server on the restored data.

readonly vaultwarden_port=18080
readonly vaultwarden_url=http://127.0.0.1:$vaultwarden_port

check() {
  local database=$work/data/db.sqlite3 integrity
  [[ -f $database ]] || { echo "No data/db.sqlite3 in the backup" >&2; return 1; }
  integrity=$(sqlite3 "$database" 'PRAGMA integrity_check;')
  echo "SQLite integrity_check: $integrity"
  [[ $integrity == ok ]] || return 1
  local users ciphers
  users=$(sqlite3 "$database" 'SELECT count(*) FROM users;') || return 1
  ciphers=$(sqlite3 "$database" 'SELECT count(*) FROM ciphers;') || return 1
  echo "Users: $users, ciphers: $ciphers"

  run_container -p "127.0.0.1:$vaultwarden_port:80" -v "$work/data:/data" \
    -e "DOMAIN=$vaultwarden_url" -e SIGNUPS_ALLOWED=false "$image" || return 1
  wait_until "vaultwarden to answer /alive" 60 curl -fs -o /dev/null "$vaultwarden_url/alive" || return 1
}

access_info() {
  echo "Vaultwarden runs at $vaultwarden_url: log in there in the browser."
}
