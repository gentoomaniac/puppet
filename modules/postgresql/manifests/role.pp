# @summary A login role in the postgresql container, with its password kept in sync.
#
# Creates the role if it's missing and sets its password. A sha256 of the password in
# `$postgresql::state_dir` tells puppet when the password changed, so the role is only
# touched on a change, not on every run. The password goes into the container through
# the environment, never on a command line.
#
# @param password The role's password.
define postgresql::role (
  Variant[String[1], Sensitive[String[1]]] $password,
) {
  include postgresql

  if $title !~ /\A[a-z_][a-z0-9_]*\z/ {
    fail("postgresql::role[${title}]: use lower case letters, digits and _ only")
  }

  $plain_password = $password.unwrap
  # unsalted, but only root can read it (the state dir is 0700) and the passwords come from Vault
  $hash = stdlib::sha256("${title}:${plain_password}")
  $hash_file = "${postgresql::state_dir}/role_${title}"
  $psql = "/usr/local/sbin/postgresql-psql ${postgresql::container}"

  $sql = @("SQL"/$)
    \set pw `printf '%s' "\$ROLE_PASSWORD"`
    SELECT 'CREATE ROLE ${title}' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${title}') \gexec
    ALTER ROLE ${title} WITH LOGIN PASSWORD :'pw';
    | SQL
  $exists = "SELECT 1 FROM pg_roles WHERE rolname = '${title}'"

  exec { "postgresql role ${title}":
    command     => "${psql} ${stdlib::shell_escape($sql)} && echo ${hash} > ${hash_file}",
    unless      => "${psql} ${stdlib::shell_escape($exists)} | grep -qx 1 && grep -qx ${hash} ${hash_file}",
    environment => ["ROLE_PASSWORD=${plain_password}"],
    provider    => shell,
    path        => ['/usr/local/sbin', '/usr/bin'],
    tries       => 3,
    try_sleep   => 10,
    require     => [
      File['/usr/local/sbin/postgresql-psql'],
      File[$postgresql::state_dir],
      Docker::Run[$postgresql::container],
    ],
  }
}
