# @summary PostgreSQL in a docker container, plus the roles and databases in it.
#
# Runs the official postgres image as the docker::run `$container`, with its data in
# `$data_dir`. The superuser password is random, made once on the host and only read by
# the image at initdb; puppet talks to the server as the superuser over the
# container's local socket (trusted by the image), see postgresql-psql.sh.
#
# Roles, databases and table privileges come from the `$roles`, `$databases` and
# `$grants` hashes (see postgresql::role, postgresql::database and postgresql::grant).
# Nothing is ever dropped or revoked: removing an entry only stops puppet from managing it.
#
# @example hiera
#   classes:
#     - postgresql
#   postgresql::ports:
#     - 5432:5432/tcp
#   postgresql::roles:
#     electricity:
#       password: "%{lookup('vault::db_electricity.value')}"
#   postgresql::databases:
#     electricity:
#       owner: electricity
#
# @param image Postgres image; postgres 18+ keeps its data in a versioned folder under
#   /var/lib/postgresql, which is why `$data_dir` is mounted there.
# @param container Name of the container and its docker::run.
# @param data_dir Host folder for the data; make it a btrfs subvolume before this class.
# @param net Docker networks to join; other containers reach the server by `$container`.
# @param ports Ports to publish, e.g. `5432:5432/tcp` for clients on other hosts.
# @param state_dir Root-only folder for the superuser password and role password hashes.
# @param roles postgresql::role resources, by name.
# @param databases postgresql::database resources, by name.
# @param grants postgresql::grant resources, by name.
class postgresql (
  String[1] $image = 'postgres:18',
  String[1] $container = 'postgres',
  Stdlib::Absolutepath $data_dir = '/srv/postgres',
  Array[String[1]] $net = ['web'],
  Array[String[1]] $ports = [],
  Stdlib::Absolutepath $state_dir = '/var/lib/puppet-postgresql',
  Hash[String[1], Hash] $roles = {},
  Hash[String[1], Hash] $databases = {},
  Hash[String[1], Hash] $grants = {},
) {
  $password_file = "${state_dir}/superuser_password"

  file { '/usr/local/sbin/postgresql-psql':
    ensure  => file,
    mode    => '0755',
    content => file('postgresql/postgresql-psql.sh'),
  }

  file { $state_dir:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0700',
  }

  # mount point only; the image keeps its data in 18/docker below it and chowns that
  file { $data_dir:
    ensure => directory,
  }

  exec { 'postgresql superuser password':
    command  => "umask 077 && openssl rand -hex 32 > ${password_file}",
    creates  => $password_file,
    provider => shell,
    path     => ['/usr/bin'],
    require  => File[$state_dir],
  }

  docker::run { $container:
    service_provider => 'systemd',
    image            => $image,
    env              => ['POSTGRES_PASSWORD_FILE=/run/secrets/postgres_password'],
    extra_parameters => ['--restart=unless-stopped'],
    net              => $net,
    ports            => $ports,
    pull_on_start    => true,
    volumes          => [
      "${data_dir}:/var/lib/postgresql",
      "${password_file}:/run/secrets/postgres_password:ro",
    ],
    require          => [
      Class['docker'],
      $net.map |$network| { Docker_network[$network] },
      File[$data_dir],
      Exec['postgresql superuser password'],
    ].flatten,
  }

  create_resources('postgresql::role', $roles)
  create_resources('postgresql::database', $databases)
  create_resources('postgresql::grant', $grants)
}
