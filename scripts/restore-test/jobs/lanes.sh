# shellcheck shell=bash disable=SC2154,SC2034  # $work, $container and $image are set by restore-test, hiera_container is read by it
# Restore test of the lanes job: loads the SQL dump into a fresh Postgres of the production
# image, PASS if it loads without a single error and the main tables hold the restored rows.
# lanes-server is not started: the database is what can fail, the attachments are plain files.

hiera_container=lanes-postgres

# The image creates the role and database below on the first start, exactly as in production,
# and the dump (pg_dump of that one database) drops and recreates the objects inside it. The
# password is a throwaway; it reaches podman through the environment, and psql itself connects
# over the local socket without one.
readonly lanes_user=lanes
readonly lanes_db=lanes
POSTGRES_PASSWORD=$(openssl rand -hex 16)
export POSTGRES_PASSWORD

psql_in_container() {
  podman exec -i -e PGOPTIONS='-c client_min_messages=warning' "$container" \
    psql -U "$lanes_user" -d "$lanes_db" "$@"
}

# The init phase of the image only listens on the socket, so TCP shows the real server
postgres_ready() { podman exec "$container" pg_isready -q -h 127.0.0.1; }

check() {
  local dump=$work/db-dump/lanes.sql
  [[ -s $dump ]] || { echo "No db-dump/lanes.sql in the backup" >&2; return 1; }
  [[ -d $work/files ]] || { echo "No files directory in the backup" >&2; return 1; }
  # psql accepts a dump that stops anywhere, pg_dump writes this line last (newer minor
  # releases follow it with a \unrestrict line)
  tail -n 5 "$dump" | grep -q 'PostgreSQL database dump complete' ||
    { echo "The dump is truncated: it lacks the closing line of pg_dump" >&2; return 1; }

  # No published port and no bind mount: the data dir stays in an anonymous volume that --rm
  # deletes, as rootless podman cannot chown a host dir to the postgres user
  run_container -e POSTGRES_PASSWORD -e "POSTGRES_USER=$lanes_user" -e "POSTGRES_DB=$lanes_db" \
    -v /var/lib/postgresql/data "$image" || return 1
  wait_until "Postgres to accept connections" 60 postgres_ready || return 1

  echo "Loading the dump..."
  psql_in_container -v ON_ERROR_STOP=1 -q -o /dev/null <"$dump" || { echo "Loading the dump failed" >&2; return 1; }

  local table rows
  for table in users boards lists cards attachments; do
    rows=$(psql_in_container -Atc "SELECT count(*) FROM $table;") || return 1
    echo "Rows in $table: $rows"
    [[ $table != users || $rows -gt 0 ]] || { echo "The restored database has no users" >&2; return 1; }
  done
  echo "Files in the backup: $(find "$work/files" -type f | wc -l)"
}

access_info() {
  echo "The restored database is in the container: podman exec -it $container psql -U $lanes_user -d $lanes_db"
}
