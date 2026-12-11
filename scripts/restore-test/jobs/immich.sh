# shellcheck shell=bash disable=SC2154,SC2034  # $work, $container and $image are set by restore-test, hiera_container is read by it
# Restore test of the immich job: loads the SQL dump into a fresh Postgres of the production
# image, PASS if it loads without a single error and the main tables hold the restored rows.
# immich-server is not started: the database is all the backup holds.

hiera_container=immich-postgres

# The dump is of the whole cluster (pg_dumpall --clean), so it drops and recreates the
# `postgres` and `template1` databases and the `postgres` role. That only works for a superuser
# of another name, connected to another database. The password is a throwaway; it reaches
# podman through the environment, and psql itself connects over the local socket without one.
readonly immich_superuser=restore
readonly immich_scratch_db=scratch
POSTGRES_PASSWORD=$(openssl rand -hex 16)
export POSTGRES_PASSWORD

psql_in_container() {
  podman exec -i -e PGOPTIONS='-c client_min_messages=warning' "$container" \
    psql -U "$immich_superuser" "$@"
}

# The init phase of the image only listens on the socket, so TCP shows the real server
postgres_ready() { podman exec "$container" pg_isready -q -h 127.0.0.1; }

check() {
  local dump=$work/db-dump/immich.sql
  [[ -s $dump ]] || { echo "No db-dump/immich.sql in the backup" >&2; return 1; }
  # psql accepts a dump that stops anywhere, pg_dumpall writes this line last
  tail -n 3 "$dump" | grep -q 'PostgreSQL database cluster dump complete' ||
    { echo "The dump is truncated: it lacks the closing line of pg_dumpall" >&2; return 1; }

  # No published port and no bind mount: the data dir stays in an anonymous volume that --rm
  # deletes, as rootless podman cannot chown a host dir to the postgres user
  run_container -e POSTGRES_PASSWORD -e "POSTGRES_USER=$immich_superuser" -e "POSTGRES_DB=$immich_scratch_db" \
    -v /var/lib/postgresql/data "$image" || return 1
  wait_until "Postgres to accept connections" 60 postgres_ready || return 1

  # What Immich's restore guide does: the vector extensions need `public` in the search path
  echo "Loading the dump..."
  sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" "$dump" |
    psql_in_container -v ON_ERROR_STOP=1 -q -d "$immich_scratch_db" -o /dev/null || { echo "Loading the dump failed" >&2; return 1; }

  local table rows
  for table in '"user"' album asset person asset_face; do
    rows=$(psql_in_container -d immich -Atc "SELECT count(*) FROM $table;") || return 1
    echo "Rows in $table: $rows"
    [[ $table != '"user"' || $rows -gt 0 ]] || { echo "The restored database has no users" >&2; return 1; }
  done
}

access_info() {
  echo "The restored database is in the container: podman exec -it $container psql -U $immich_superuser -d immich"
}
