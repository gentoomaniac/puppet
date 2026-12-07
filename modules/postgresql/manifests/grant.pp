# @summary Privileges for a role on tables in a database of the postgresql container.
#
# Grants `$privileges` on each of `$tables` in `$database` to `$role`. Puppet checks with
# has_table_privilege and only grants what's missing. The tables must already exist,
# e.g. created by the application's migrations; until then every run reports the
# failed GRANT. Nothing is revoked.
#
# @example From hiera via postgresql::grants
#   postgresql::grants:
#     spot_price_fetcher on spot_price:
#       role: spot_price_fetcher
#       database: electricity
#       tables:
#         - spot_price
#       privileges:
#         - SELECT
#         - INSERT
#         - UPDATE
#
# @param role Role that gets the privileges; must be a postgresql::role.
# @param database Database the tables are in.
# @param tables Tables, optionally schema-qualified (schema.table).
# @param privileges Table privileges, e.g. SELECT, INSERT, UPDATE, DELETE.
define postgresql::grant (
  String[1] $role,
  String[1] $database,
  Array[String[1], 1] $tables,
  Array[Enum['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'], 1] $privileges,
) {
  include postgresql

  [$role, $database].each |$ident| {
    if $ident !~ /\A[a-z_][a-z0-9_]*\z/ {
      fail("postgresql::grant[${title}]: '${ident}' is not a lower case identifier")
    }
  }
  $tables.each |$table| {
    if $table !~ /\A[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)?\z/ {
      fail("postgresql::grant[${title}]: '${table}' is not a lower case table name")
    }
  }

  $psql = "/usr/local/sbin/postgresql-psql ${postgresql::container}"
  $privilege_list = $privileges.unique.join(', ')
  $sql = "GRANT ${privilege_list} ON TABLE ${tables.join(', ')} TO ${role};"
  # has_table_privilege with a list is true if any of them is held, so check each one
  $all_checks = $tables.map |$table| {
    $privileges.unique.map |$privilege| { "has_table_privilege('${role}', '${table}', '${privilege}')" }
  }.flatten.join(' AND ')
  $check = "SELECT ${all_checks}"

  exec { "postgresql grant ${title}":
    command   => "${psql} ${stdlib::shell_escape($sql)} ${database}",
    unless    => "${psql} ${stdlib::shell_escape($check)} ${database} | grep -qx t",
    provider  => shell,
    path      => ['/usr/local/sbin', '/usr/bin'],
    tries     => 3,
    try_sleep => 10,
    require   => [
      File['/usr/local/sbin/postgresql-psql'],
      Docker::Run[$postgresql::container],
      Postgresql::Role[$role],
      Postgresql::Database[$database],
    ],
  }
}
