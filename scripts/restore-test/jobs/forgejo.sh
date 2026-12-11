# shellcheck shell=bash disable=SC2154  # $work, $container and $image are set by restore-test
# Restore test of the forgejo job: sqlite checks, then the server on the restored data, PASS if
# /api/v1/version answers. The restored app.ini and database hold push mirrors with credentials,
# webhooks and mail settings, and the repositories are not part of the backup. A test instance
# that pushed its empty repositories to those mirrors could wipe the real remote branches, so
# nothing may leave the container (see the README):
#  1. the container has no network at all, only its own loopback,
#  2. the features that contact the outside are switched off in the config as well,
#  3. the check fails if the container can reach the internet after all.

readonly forgejo_port=18083
readonly forgejo_url=http://127.0.0.1:$forgejo_port
forgejo_bridge_pid=

# Every outgoing feature of the config cheat sheet, as environment overrides: the image writes
# them into the restored app.ini on start. A dot in a section name is written _0X2E_.
# This is the second layer, --network none is the guarantee.
readonly forgejo_offline_env=(
  # mirrors: the update_mirrors cron task pulls and pushes them
  FORGEJO__mirror__ENABLED=false
  FORGEJO__mirror__DISABLE_NEW_PULL=true
  FORGEJO__mirror__DISABLE_NEW_PUSH=true
  FORGEJO__cron_0X2E_update_mirrors__ENABLED=false
  FORGEJO__cron_0X2E_update_mirrors__PULL_LIMIT=0
  FORGEJO__cron_0X2E_update_mirrors__PUSH_LIMIT=0
  FORGEJO__cron_0X2E_update_checker__ENABLED=false
  FORGEJO__cron_0X2E_sync_external_users__ENABLED=false
  # webhooks may only call an address of the documentation range, and migrations only a domain
  # that does not exist
  FORGEJO__security__DISABLE_WEBHOOKS=true
  FORGEJO__webhook__ALLOWED_HOST_LIST=192.0.2.1/32
  FORGEJO__migrations__ALLOWED_DOMAINS=restore-test.invalid
  FORGEJO__migrations__ALLOW_LOCALNETWORKS=false
  # mail, in and out
  FORGEJO__mailer__ENABLED=false
  FORGEJO__service__ENABLE_NOTIFY_MAIL=false
  FORGEJO__email_0X2E_incoming__ENABLED=false
  # federation, external sign-in, CDNs and avatar services, workflows
  FORGEJO__federation__ENABLED=false
  FORGEJO__openid__ENABLE_OPENID_SIGNIN=false
  FORGEJO__server__OFFLINE_MODE=true
  FORGEJO__server__ENABLE_ACME=false
  FORGEJO__picture__ENABLE_FEDERATED_AVATAR=false
  FORGEJO__badges__ENABLED=false
  FORGEJO__actions__ENABLED=false
)

# podman cannot publish a port of a container without network, so every connection to the
# published port runs `nc` inside the container through podman exec
start_forgejo_bridge() {
  # Its own session, so that cleanup can stop the listener and every connection it forked
  setsid socat "TCP-LISTEN:$forgejo_port,bind=127.0.0.1,reuseaddr,fork" \
    "EXEC:podman exec -i $container nc 127.0.0.1 3000" &
  forgejo_bridge_pid=$!
}

# Stops the listener first, then whatever it forked, and waits for all of it
job_cleanup() {
  if [[ -z $forgejo_bridge_pid ]]; then return; fi
  kill "$forgejo_bridge_pid" 2>/dev/null || true
  kill -- "-$forgejo_bridge_pid" 2>/dev/null || true
  wait "$forgejo_bridge_pid" 2>/dev/null || true
  # setsid made the listener a group leader: its connection children are in that
  # group and are not our children, so poll the group until it is empty
  local tries
  for tries in {1..50}; do
    pgrep -g "$forgejo_bridge_pid" >/dev/null || break
    if ((tries == 30)); then kill -KILL -- "-$forgejo_bridge_pid" 2>/dev/null || true; fi
    sleep 0.1
  done
  if pgrep -g "$forgejo_bridge_pid" >/dev/null; then
    echo "WARNING: bridge processes of group $forgejo_bridge_pid still running" >&2
  fi
  forgejo_bridge_pid=
}

# Fails unless Forgejo itself answers: a JSON object with a version, no redirect followed
forgejo_version() { curl -fsS --max-time 5 --max-redirs 0 "$1/api/v1/version" | jq -er .version; }
forgejo_published_answers() { forgejo_version "$forgejo_url" >/dev/null; }
forgejo_answers() { podman exec "$container" curl -fsS --max-time 5 --max-redirs 0 http://127.0.0.1:3000/api/v1/version | jq -e .version >/dev/null; }

# Proves from the outside and the inside that the container has no way out. Every failure of a
# probe counts as a failure of the proof, never as isolation.
assert_no_network() {
  local mode interfaces routes code=0
  mode=$(podman inspect -f '{{.HostConfig.NetworkMode}}' "$container") || return 1
  [[ $mode == none ]] || { echo "The container's network mode is '$mode', not none" >&2; return 1; }
  interfaces=$(podman exec "$container" ls /sys/class/net) || return 1
  [[ $interfaces == lo ]] || { echo "The container has network interfaces besides lo: $interfaces" >&2; return 1; }
  # /proc/net/route lists one line (the header) without any route
  routes=$(podman exec "$container" sh -c 'wc -l </proc/net/route') || return 1
  [[ ${routes%% *} == 1 ]] || { echo "The container has IPv4 routes" >&2; return 1; }
  # curl is in the image (forgejo_answers uses it): exit code 7 is "failed to connect", nothing
  # else (not 28 timeout, not a missing tool) counts
  podman exec "$container" curl -sS --max-time 3 -o /dev/null http://1.1.1.1/ 2>/dev/null || code=$?
  [[ $code == 7 ]] || { echo "Connecting to 1.1.1.1 from the container gave curl exit code $code, expected 7" >&2; return 1; }
}

# Every override must have landed in the app.ini that the instance reads, as the exact value
assert_overrides_applied() {
  local ini
  ini=$(podman exec "$container" cat /data/gitea/conf/app.ini) || return 1
  python3 -I -c '
import configparser, sys

ini = configparser.RawConfigParser(strict=False, interpolation=None)
ini.optionxform = str
# the first keys (APP_NAME) come before any section
ini.read_string("[global]\n" + sys.argv[1])
failed = False
for override in sys.argv[2:]:
    name, value = override.removeprefix("FORGEJO__").split("=", 1)
    section, key = name.split("__", 1)
    section = section.replace("_0X2E_", ".")
    if ini.get(section, key, fallback=None) != value:
        print(f"app.ini lacks {key} = {value} in [{section}]", file=sys.stderr)
        failed = True
sys.exit(failed)
' "$ini" "${forgejo_offline_env[@]}"
}

sqlite_count() { sqlite3 "$work/data/gitea/gitea.db" "SELECT count(*) FROM $1;"; }

check() {
  local database=$work/data/gitea/gitea.db integrity table count restored_users
  [[ -s $database ]] || { echo "No data/gitea/gitea.db in the backup" >&2; return 1; }
  [[ -s $work/data/gitea/conf/app.ini ]] || { echo "No data/gitea/conf/app.ini in the backup" >&2; return 1; }
  integrity=$(sqlite3 "$database" 'PRAGMA integrity_check;') || return 1
  echo "SQLite integrity_check: $integrity"
  [[ $integrity == ok ]] || return 1
  for table in user repository push_mirror webhook; do
    count=$(sqlite_count "$table") || return 1
    echo "Rows in $table: $count"
  done
  # What `forgejo admin user list` shows: individuals and remote users, not organizations
  restored_users=$(sqlite3 "$database" 'SELECT count(*) FROM user WHERE type IN (0, 5);') || return 1
  echo "Users that can sign in or federate (type 0 or 5): $restored_users"
  [[ $restored_users -gt 0 ]] || { echo "The restored database has no users" >&2; return 1; }

  # The repositories are not in the backup; Forgejo starts with none on disk. As in palworld.sh,
  # the container's root can only chown files whose group is mapped in the user namespace.
  mkdir -p "$work/data/git" || return 1
  # tar made it private (umask 077), the git user of the container must enter /data
  chmod 0755 "$work/data" || return 1
  local mapped_gid
  mapped_gid=$(podman unshare cat /proc/self/gid_map | awk 'NR == 1 { print $2 }') || return 1
  chgrp -R "$mapped_gid" "$work" || return 1

  local env_args=(-e USER_UID=1000 -e USER_GID=1000 -e FORGEJO__database__DB_TYPE=sqlite3
    -e FORGEJO__database__PATH=/data/gitea/gitea.db
    -e "FORGEJO__server__ROOT_URL=$forgejo_url/" -e FORGEJO__server__DOMAIN=127.0.0.1 -e FORGEJO__server__SSH_DOMAIN=127.0.0.1
    -e FORGEJO__server__DISABLE_SSH=true)
  local setting
  for setting in "${forgejo_offline_env[@]}"; do env_args+=(-e "$setting"); done
  run_container --network none "${env_args[@]}" -v "$work/data:/data" "$image" || return 1
  wait_until "Forgejo to answer /api/v1/version" 120 forgejo_answers || return 1

  assert_no_network || return 1
  echo "The container has no network: mode none, only lo, no route, no connection to 1.1.1.1"
  assert_overrides_applied || return 1
  echo "All ${#forgejo_offline_env[@]} offline overrides are in app.ini"

  # The instance must serve the restored database, not a fresh one
  local listed
  listed=$(podman exec -u git "$container" forgejo admin user list --config /data/gitea/conf/app.ini | tail -n +2 | wc -l) || return 1
  [[ $listed == "$restored_users" ]] || { echo "Forgejo lists $listed users, the restored database has $restored_users" >&2; return 1; }
  echo "Forgejo lists the $listed restored users"

  start_forgejo_bridge || return 1
  sleep 1 || return 1
  kill -0 "$forgejo_bridge_pid" 2>/dev/null || { echo "socat did not start" >&2; return 1; }
  ss -Hltnp "sport = :$forgejo_port" | grep -q "pid=$forgejo_bridge_pid," ||
    { echo "Port $forgejo_port is not bound by our socat (is another service on it?)" >&2; return 1; }
  wait_until "Forgejo to answer on the published port" 15 forgejo_published_answers || return 1
  local version
  version=$(forgejo_version "$forgejo_url") || return 1
  echo "Server reports version $version"
}

access_info() {
  echo "Forgejo runs at $forgejo_url without any network access: log in with a restored account."
  echo "Its repositories are empty (they are not part of the backup)."
}
