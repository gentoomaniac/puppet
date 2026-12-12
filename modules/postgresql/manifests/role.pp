# @summary A role in the postgresql container: login or group role, password, memberships.
#
# Creates the role if it's missing, then sets LOGIN or NOLOGIN, the password (if given) and
# grants the roles in `$member_of`. A sha256 of all of that in `$postgresql::state_dir`
# tells puppet when something changed, so the role is only touched on a change, not on
# every run. The password goes into the container through the environment, never on a
# command line.
#
# Nothing is taken away: a role dropped from `$member_of` keeps its membership, and a
# password removed from hiera stays set in the database.
#
# @example A group role and a login role in it
#   postgresql::roles:
#     tariff_editor:
#       login: false
#     grafana_tariff:
#       password: "%{lookup('secret_db_grafana_tariff.value')}"
#       member_of:
#         - tariff_editor
#
# @param login Whether the role may log in; a login role needs a password.
# @param password The role's password.
# @param member_of Roles this role is granted (must be postgresql::role resources too).
define postgresql::role (
  Boolean $login = true,
  Optional[Variant[String[1], Sensitive[String[1]]]] $password = undef,
  Array[String[1]] $member_of = [],
) {
  include postgresql

  ([$title] + $member_of).each |$ident| {
    if $ident !~ /\A[a-z_][a-z0-9_]*\z/ {
      fail("postgresql::role[${title}]: '${ident}' is not a lower case identifier")
    }
  }
  if $login and $password =~ Undef {
    fail("postgresql::role[${title}]: a login role needs a password")
  }

  $plain_password = $password ? {
    undef   => '',
    default => $password.unwrap,
  }
  $groups = $member_of.unique.sort
  # unsalted, but only root can read it (the state dir is 0700) and the passwords come from Vault
  $hash = stdlib::sha256("${title}:${login}:${groups.join(',')}:${plain_password}")
  $hash_file = "${postgresql::state_dir}/role_${title}"
  $psql = "/usr/local/sbin/postgresql-psql ${postgresql::container}"

  $login_option = $login ? {
    true  => 'LOGIN',
    false => 'NOLOGIN',
  }
  $password_sql = $password ? {
    undef   => { set => '', option => '' },
    default => { set => "\\set pw `printf '%s' \"\$ROLE_PASSWORD\"`\n", option => " PASSWORD :'pw'" },
  }
  # an empty ROLE_PASSWORD= makes puppet warn on every run
  $password_env = $password ? {
    undef   => [],
    default => ["ROLE_PASSWORD=${plain_password}"],
  }
  $grants = $groups.map |$group| { "GRANT ${group} TO ${title};\n" }.join

  $sql = @("SQL"/L)
    ${password_sql['set']}\
    SELECT 'CREATE ROLE ${title}' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${title}') \gexec
    ALTER ROLE ${title} WITH ${login_option}${password_sql['option']};
    ${grants}\
    | SQL
  $exists = "SELECT 1 FROM pg_roles WHERE rolname = '${title}'"

  exec { "postgresql role ${title}":
    command     => "${psql} ${stdlib::shell_escape($sql)} && echo ${hash} > ${hash_file}",
    unless      => "${psql} ${stdlib::shell_escape($exists)} | grep -qx 1 && grep -qx ${hash} ${hash_file}",
    environment => $password_env,
    provider    => shell,
    path        => ['/usr/local/sbin', '/usr/bin'],
    tries       => 3,
    try_sleep   => 10,
    require     => [
      File['/usr/local/sbin/postgresql-psql'],
      File[$postgresql::state_dir],
      Docker::Run[$postgresql::container],
      $groups.map |$group| { Postgresql::Role[$group] },
    ].flatten,
  }
}
