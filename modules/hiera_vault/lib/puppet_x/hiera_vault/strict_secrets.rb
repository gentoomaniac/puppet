# Local addition to the vendored hiera_vault module (not part of upstream).
#
# A secret that is missing, lacks the requested field or is empty must fail the
# run. Puppet would not: a hiera interpolation `%{lookup('vault::x.value')}`
# looks the key up with the default '' (Puppet::Pops::Lookup::Interpolation),
# so a miss turns into an empty string, and a field that holds '' is found.
# This takes the default away from vault:: keys and rejects empty values.

require 'puppet'

module PuppetX
  module HieraVault
    module StrictSecrets
      # The keys the backend is confined to (confine_to_keys in hiera.yaml)
      VAULT_KEY = /\Avault::/

      def lookup(name, value_type, default_value, has_default, merge, lookup_invocation)
        return super unless name.is_a?(String) && name.match?(VAULT_KEY)

        value = super(name, value_type, nil, false, merge, lookup_invocation)
        raise Puppet::DataBinding::LookupError, "[hiera-vault] the value of '#{name}' is empty" if value.nil? || value == ''

        value
      end

      Puppet::Pops::Lookup.singleton_class.prepend(self)
    end
  end
end
