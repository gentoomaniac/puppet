#!/bin/sh
# Runs SQL as the postgres superuser inside a postgres container and prints the
# result as bare values (unaligned, tuples only), so callers can grep it.
#
#   postgresql-psql CONTAINER SQL [DATABASE]
#
# DATABASE defaults to postgres; grants on tables need the table's database.
#
# Waits up to 60s for the server first. On the very first start that can be the
# image's temporary initdb server, which then restarts; callers retry (exec tries).
# ROLE_PASSWORD from the caller's environment is passed into the container, so SQL
# can read it with
#   \set pw `printf '%s' "$ROLE_PASSWORD"`
# and the password never shows up in a command line.
set -eu

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: postgresql-psql CONTAINER SQL [DATABASE]" >&2
  exit 2
fi
container=$1
sql=$2
database=${3:-postgres}

tries=0
until docker exec "$container" pg_isready -q -U postgres 2>/dev/null; do
  tries=$((tries + 1))
  if [ "$tries" -ge 30 ]; then
    echo "postgresql-psql: ${container} is not accepting connections after 60s" >&2
    exit 1
  fi
  sleep 2
done

printf '%s\n' "$sql" |
  docker exec -i -e ROLE_PASSWORD "$container" psql -U postgres -d "$database" -v ON_ERROR_STOP=1 -qtAX
