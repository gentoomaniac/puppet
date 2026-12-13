# @summary QEMU guest agent on Proxmox VMs
#
# Lets Proxmox (and the terraform provider, which waits for the agent when the VM has
# `agent.enabled`) read the VM's IPs, freeze filesystems for backups and shut it down cleanly.
# Only on VMs: facter reports `virtual` as `kvm` there.
#
# No service resource: the unit is static, and the package's udev rule starts it when the
# agent's virtio port appears, i.e. once the VM has Proxmox's agent option. On a VM without
# that option there is no port, and `ensure => running` would fail every run. Installing the
# package doesn't replay udev events, so the first install triggers them once for a VM that
# already has the port.
class hostbase::qemu_guest_agent {
  if $facts['virtual'] == 'kvm' {
    package { 'qemu-guest-agent':
      ensure => installed,
    }

    exec { 'start qemu-guest-agent via udev':
      command     => '/usr/bin/udevadm trigger --action=add --subsystem-match=virtio-ports',
      refreshonly => true,
      subscribe   => Package['qemu-guest-agent'],
    }
  }
}
