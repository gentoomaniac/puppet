# shellcheck shell=bash disable=SC2154  # $work, $container and $image are set by restore-test
# Restore test of the vault job: starts the vault server on the restored storage,
# lets the user unseal it and, optionally, read a secret.

readonly vault_port=18200
export VAULT_ADDR=http://127.0.0.1:$vault_port
# A vault CLI environment from the shell must not leak into the test
unset VAULT_TOKEN VAULT_NAMESPACE VAULT_CACERT VAULT_CAPATH VAULT_CLIENT_CERT VAULT_CLIENT_KEY

# Exit code 0 is unsealed and 2 is sealed, both mean the server answers
vault_answers() {
  local code=0
  vault status >/dev/null 2>&1 || code=$?
  ((code == 0 || code == 2))
}

# Prints true or false. Fails on anything else (no answer, not JSON), so a
# missing server can never look unsealed. vault status exits 2 when sealed.
vault_sealed() {
  local json state code=0
  json=$(vault status -format=json 2>/dev/null) || code=$?
  ((code == 0 || code == 2)) || return 1
  state=$(jq -r '.sealed' <<<"$json" 2>/dev/null) || return 1
  [[ $state == true || $state == false ]] || return 1
  echo "$state"
}

# --entrypoint skips the image's chown and su-exec: rootless podman maps the
# container's root to the user, who owns the restored files.
check() {
  run_container -p "127.0.0.1:$vault_port:8200" --entrypoint vault -e VAULT_DISABLE_MLOCK=true \
    -v "$work/conf:/vault/config:ro" -v "$work/data:/data" \
    "$image" server -config /vault/config/config.hcl || return 1
  wait_until "vault to answer" 60 vault_answers || return 1

  local sealed
  while sealed=$(vault_sealed) && [[ $sealed == true ]]; do
    echo "Vault is sealed. Enter an unseal key (input is hidden)."
    vault operator unseal >/dev/null || return 1
  done
  [[ $sealed == false ]] || { echo "Cannot read the seal state from vault status" >&2; return 1; }

  local token
  read -rs -p "Vault token to read puppet/common (Enter to skip): " token || true
  echo
  [[ -z $token ]] || VAULT_TOKEN=$token vault kv list puppet/common || return 1
}

access_info() {
  echo "Vault is unsealed at $VAULT_ADDR (export VAULT_ADDR=$VAULT_ADDR; vault login)."
}
