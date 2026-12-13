define hostbase::dotfiles_user (
  $user = $name,
){
  if $user == 'root' {
    $base_dir = '/root'
  } else {
    $base_dir = "/home/${user}"
  }

  file { "${base_dir}/.go":
    ensure => absent,
    force  => true,
  }
  file { "${base_dir}/.cache/go-build":
    ensure => absent,
    force  => true,
  }
  file { "${base_dir}/snap":
    ensure => absent,
    force  => true,
  }

  file { "${base_dir}/.config":
    ensure => directory,
    owner  => $user,
    group  => $user,
  }

  # git runs as the owning user, so the checkout never trips git's safe.directory check and
  # every file is the user's anyway. No owner/group: with them vcsrepo chowns the whole tree
  # after each fetch and fails when git's background maintenance removes
  # .git/objects/maintenance.lock in the middle of it.
  vcsrepo { "${base_dir}/.config/dotfiles":
    ensure   => latest,
    provider => git,
    source   => 'https://github.com/gentoomaniac/dotfiles.git',
    revision => 'master',
    user     => $user,
    require  => [File["${base_dir}/.config"]],
  }
  file { "${base_dir}/.bashrc":
    ensure  => link,
    target  => "${base_dir}/.config/dotfiles/.bashrc",
    owner   => $user,
    group   => $user,
    require => Vcsrepo["${base_dir}/.config/dotfiles"],
  }
  file { "${base_dir}/.bashrc.d":
    ensure  => link,
    target  => "${base_dir}/.config/dotfiles/.bashrc.d",
    owner   => $user,
    group   => $user,
    require => Vcsrepo["${base_dir}/.config/dotfiles"],
  }
  file { "${base_dir}/.bash_completion.d":
    ensure  => link,
    target  => "${base_dir}/.config/dotfiles/.bash_completion.d",
    owner   => $user,
    group   => $user,
    require => Vcsrepo["${base_dir}/.config/dotfiles"],
  }
  file { "${base_dir}/.ssh":
    ensure => directory,
    owner  => $user,
    group  => $user,
    mode   => '0700',
  }
  file { "${base_dir}/.ssh/environment":
    ensure  => file,
    owner   => $user,
    group   => $user,
    mode    => '0600',
    force   => true,
    require => File["${base_dir}/.ssh"],
  }
  file { "${base_dir}/.gitconfig":
    ensure  => link,
    target  => "${base_dir}/.config/dotfiles/.gitconfig-servers",
    owner   => $user,
    group   => $user,
    require => Vcsrepo["${base_dir}/.config/dotfiles"],
  }

  # the full nvim config (plugins, LSPs via npm/go) takes too much space on servers
  file { [
    "${base_dir}/.config/nvim",
    "${base_dir}/.local/share/nvim",
    "${base_dir}/.local/state/nvim",
    "${base_dir}/.cache/nvim",
  ]:
    ensure => absent,
    force  => true,
  }
}
