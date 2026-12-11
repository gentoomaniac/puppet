# @summary
#   Creates a docker::run for every entry of $instance (from hiera).
#
#   Not part of the forge module: added here for hiera-driven containers.
#
# @param instance
#   docker::run title => parameters
#
class docker::run_instance (
  Hash $instance
) {
  # hiera interpolates a secret it cannot read (not in Vault, or no access for this host) as an
  # empty string. A container started with an empty password fails in confusing ways (Postgres
  # restarting, Nextcloud's install retrying), so stop the whole run and name the variables instead.
  # Only names ending in PASSWORD, SECRET or TOKEN are checked; secrets in config files are not.
  $instance.each |$title, $params| {
    if $params['ensure'] != 'absent' {
      $empty = [$params['env']].flatten.filter |$entry| {
        $entry =~ String and $entry =~ /\A[A-Za-z0-9_]*(PASSWORD|SECRET|TOKEN)=\z/
      }
      unless $empty.empty {
        $names = $empty.map |$entry| { regsubst($entry, '=\z', '') }.join(', ')
        fail("docker::run_instance: ${title} has empty variables: ${names}; is the secret in Vault and readable by this host?")
      }
    }
  }

  create_resources(docker::run, $instance)
}
