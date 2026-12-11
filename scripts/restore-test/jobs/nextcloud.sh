# shellcheck shell=bash disable=SC2154,SC2034  # $here, $work, $container and $image are set by restore-test, hiera_container is read by it
# Restore test of the nextcloud job: loads the SQL dump into a fresh Postgres of the production
# image, starts Nextcloud (image of production) on the restored config and data and checks that
# it is installed, that occ sees the restored users and counts what the family put in.
# The containers (Postgres, Valkey, Nextcloud) share one network that has nothing but a loopback:
# the restored config holds the mail, app store and Collabora settings of the real instance, and
# nothing may reach them.
# Apache is not started, occ through podman exec is all the test needs.

hiera_container=nextcloud

readonly nextcloud_superuser=restore
readonly nextcloud_scratch_db=scratch
db_container=$container-db
redis_container=$container-redis
POSTGRES_PASSWORD=$(openssl rand -hex 16)
export POSTGRES_PASSWORD

# The others share the network of the database container, which podman refuses to remove first
job_cleanup() {
  podman rm -f "$container" "$redis_container" >/dev/null 2>&1 || true
  podman rm -f "$db_container" >/dev/null 2>&1 || true
}

psql_in_db_container() {
  podman exec -i -e PGOPTIONS='-c client_min_messages=warning' "$db_container" \
    psql -U "$nextcloud_superuser" "$@"
}

occ() { podman exec "$container" php /var/www/html/occ "$@"; }

# The init phase of the image only listens on the socket, so TCP shows the real server
postgres_ready() { podman exec "$db_container" pg_isready -q -h 127.0.0.1; }

# The backup holds no Nextcloud code, so the entrypoint finds no version.php in the restored
# html, takes it for a new instance, copies the code of the image next to the restored config
# and data and logs this line at the end
nextcloud_initialized() { podman logs "$container" 2>&1 | grep -q 'Initializing finished'; }

# The entrypoint has done all it does before it starts the web server (here: the command)
nextcloud_started() { podman logs "$container" 2>&1 | grep -q 'docker-entrypoint-hooks.d/before-starting'; }

# run_nextcloud [PODMAN RUN OPTION...]: Nextcloud of the production image on the restored html, in
# the network of the database container, as the user of this test mapped to www-data
run_nextcloud() {
  run_container --network "container:$db_container" --userns=keep-id:uid=33,gid=33 --user 33:33 \
    "$@" -v "$work/html:/var/www/html" "$image" sleep infinity
}

# json_field NAME < json: prints a field of the JSON object on stdin as JSON (true, "35.0.4")
json_field() { python3 -c 'import json, sys; d = json.load(sys.stdin); print(json.dumps(d[sys.argv[1]]) if sys.argv[1] in d else "")' "$1"; }

# Prints the count of rows of a table of the restored database
count_rows() { psql_in_db_container -d nextcloud -Atc "SELECT count(*) FROM $1;"; }

check() {
  local dump=$work/db-dump/nextcloud.sql
  [[ -s $dump ]] || { echo "No db-dump/nextcloud.sql in the backup" >&2; return 1; }
  # psql accepts a dump that stops anywhere, pg_dumpall writes this line last
  tail -n 3 "$dump" | grep -q 'PostgreSQL database cluster dump complete' ||
    { echo "The dump is truncated: it lacks the closing line of pg_dumpall" >&2; return 1; }
  [[ -s $work/html/config/config.php ]] || { echo "No html/config/config.php in the backup" >&2; return 1; }

  # No bind mount for the data dir: rootless podman cannot chown a host dir to the postgres user
  podman rm -f "$db_container" >/dev/null 2>&1 || true
  podman run --rm -d --name "$db_container" --network none \
    -e POSTGRES_PASSWORD -e "POSTGRES_USER=$nextcloud_superuser" -e "POSTGRES_DB=$nextcloud_scratch_db" \
    -v /var/lib/postgresql/data "$(python3 "$here/hiera-image.py" nextcloud-postgres)" >/dev/null || return 1
  wait_until "Postgres to accept connections" 60 postgres_ready || return 1

  # A superuser of another name than the dump's, as the dump drops and recreates its roles
  echo "Loading the dump..."
  psql_in_db_container -v ON_ERROR_STOP=1 -q -d "$nextcloud_scratch_db" -o /dev/null <"$dump" ||
    { echo "Loading the dump failed" >&2; return 1; }

  # The config uses Redis for the cache and file locks, occ fails without it
  podman rm -f "$redis_container" >/dev/null 2>&1 || true
  podman run --rm -d --name "$redis_container" --network "container:$db_container" \
    "$(python3 "$here/hiera-image.py" nextcloud-redis)" >/dev/null || return 1
  wait_until "Valkey to answer" 30 podman exec "$redis_container" valkey-cli ping || return 1

  # Joins the network of the database container, which podman allows no host entries for: the
  # restored config gets the loopback address instead of the production names of the database
  # and of Redis (the install wrote the Redis host into config.php, from the environment). The
  # files belong to the user running this test, who is www-data in the container, so the
  # image's entrypoint (which then runs as that user, not as root) can write to them.
  local config=$work/html/config/config.php
  sed -i -e "s|^\( *'dbhost' => \)'[^']*'|\1'127.0.0.1'|" -e "s|^\( *'host' => \)'tcp://[^']*'|\1'tcp://127.0.0.1'|" "$config" || return 1
  grep -q "^ *'dbhost' => '127.0.0.1'," "$config" || { echo "No dbhost in the restored config.php" >&2; return 1; }

  # Step 1 of a real restore (README): the image fills the empty html with its code, started
  # without the install variables, which would run maintenance:install over the restored config
  run_nextcloud -e NEXTCLOUD_UPDATE=1 || return 1
  wait_until "the Nextcloud image to initialize" 120 nextcloud_initialized || return 1

  # The backup is taken in maintenance mode, so the restored config says it is on
  local maintenance
  maintenance=$(occ maintenance:mode) || return 1
  echo "Restored state: $maintenance"
  occ maintenance:mode --off >/dev/null || { echo "Could not turn maintenance mode off" >&2; return 1; }
  # The image may be newer than the backup (occ refuses to upgrade in maintenance mode); a no-op otherwise
  occ upgrade >/dev/null || { echo "occ upgrade failed" >&2; return 1; }

  # Step 2: the service as production starts it, with the install variables and the restored
  # data. The entrypoint must find the instance installed and leave it alone: with the install
  # variables and a config.php that says installed, a start that took it for new would run
  # maintenance:install, fail and exit. Without REDIS_HOST: the entrypoint writes a PHP ini file
  # for it, which only root can do, and the config.php has the Redis host anyway.
  echo "Starting it again with the production install variables..."
  podman rm -f -t 0 "$container" >/dev/null || return 1
  run_nextcloud -e NEXTCLOUD_UPDATE=1 \
    -e POSTGRES_HOST=127.0.0.1 -e POSTGRES_DB=nextcloud -e POSTGRES_USER=nextcloud -e POSTGRES_PASSWORD=unused \
    -e NEXTCLOUD_ADMIN_USER=admin -e NEXTCLOUD_ADMIN_PASSWORD=unused || return 1
  wait_until "the entrypoint to finish" 120 nextcloud_started || return 1
  if podman logs "$container" 2>&1 | grep -q -e 'New nextcloud instance' -e 'Starting nextcloud installation'; then
    echo "The entrypoint took the restored instance for a new one" >&2
    return 1
  fi
  [[ $(podman inspect -f '{{.State.Running}}' "$container") == true ]] || { echo "The container exited" >&2; return 1; }

  local status
  status=$(occ status --output=json) || { echo "occ status failed" >&2; return 1; }
  [[ $(json_field installed <<<"$status") == true ]] || { echo "occ status: not installed: $status" >&2; return 1; }
  [[ $(json_field maintenance <<<"$status") == false ]] || { echo "occ status: still in maintenance mode: $status" >&2; return 1; }
  [[ $(json_field needsDbUpgrade <<<"$status") == false ]] || { echo "occ status: needs a database upgrade: $status" >&2; return 1; }
  echo "Nextcloud $(json_field versionstring <<<"$status") is installed"

  # The users of the database must be the ones occ lists, which also proves that the restored
  # config.php connects to the restored database (not that its password is right: Postgres
  # trusts connections over the loopback)
  local users_in_db users_in_occ
  users_in_db=$(count_rows oc_users) || return 1
  users_in_occ=$(occ user:list --output=json | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))') ||
    { echo "occ user:list failed" >&2; return 1; }
  echo "Users: $users_in_db in oc_users, $users_in_occ in occ user:list"
  [[ $users_in_db -gt 0 && $users_in_db == "$users_in_occ" ]] || { echo "The users of the database and of occ differ or there are none" >&2; return 1; }

  local table rows
  for table in oc_calendars oc_calendarobjects oc_addressbooks oc_cards oc_filecache; do
    rows=$(count_rows "$table") || return 1
    echo "Rows in $table: $rows"
  done
}

access_info() {
  echo "Nextcloud (without a web server) and its database are running:"
  echo "  podman exec -it $container php /var/www/html/occ list"
  echo "  podman exec -it $db_container psql -U $nextcloud_superuser -d nextcloud"
}
