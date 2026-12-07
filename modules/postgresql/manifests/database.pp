# @summary A database in the postgresql container, owned by a postgresql::role.
#
# Creates the database if it's missing and keeps its owner. The owner gets all rights
# on it; other roles get none beyond postgres' defaults.
#
# @param owner Role that owns the database; must be a postgresql::role.
# @param encoding Encoding at creation; not changed afterwards.
define postgresql::database (
  String[1] $owner = $title,
  String[1] $encoding = 'UTF8',
) {
  include postgresql

  [$title, $owner].each |$ident| {
    if $ident !~ /\A[a-z_][a-z0-9_]*\z/ {
      fail("postgresql::database[${title}]: '${ident}' is not a lower case identifier")
    }
  }
  if $encoding !~ /\A[A-Za-z0-9_]+\z/ {
    fail("postgresql::database[${title}]: '${encoding}' is not an encoding name")
  }

  $psql = "/usr/local/sbin/postgresql-psql ${postgresql::container}"

  $sql = @("SQL"/$)
    SELECT 'CREATE DATABASE ${title} OWNER ${owner} ENCODING ''${encoding}'' TEMPLATE template0' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${title}') \gexec
    ALTER DATABASE ${title} OWNER TO ${owner};
    | SQL
  $ok = "SELECT 1 FROM pg_database WHERE datname = '${title}' AND pg_get_userbyid(datdba) = '${owner}'"

  exec { "postgresql database ${title}":
    command   => "${psql} ${stdlib::shell_escape($sql)}",
    unless    => "${psql} ${stdlib::shell_escape($ok)} | grep -qx 1",
    provider  => shell,
    path      => ['/usr/local/sbin', '/usr/bin'],
    tries     => 3,
    try_sleep => 10,
    require   => [
      File['/usr/local/sbin/postgresql-psql'],
      Docker::Run[$postgresql::container],
      Postgresql::Role[$owner],
    ],
  }
}
