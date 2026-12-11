# shellcheck shell=bash
# Sourced by backup-run and backup-gcs-inventory (installed in /usr/local/lib/backup).
# Nothing runs on sourcing; the caller sets the shell options.

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# gcs_authorize <scope> <key file> <work dir> <header file>
# Trades a JWT signed with the service-account key for an access token and leaves
# it in an `Authorization` header file for curl. Key, JWT and token only pass
# through files in the work dir (the caller removes it) and shell builtins, never
# through the argument list or environment of another process.
gcs_authorize() {
  local scope=$1 key_file=$2 work_dir=$3 header_file=$4
  local private_key=$work_dir/gcs-private-key.pem
  local token_request=$work_dir/gcs-token-request token_response=$work_dir/gcs-token-response
  local email token_uri claims unsigned signature token
  email=$(jq -er .client_email "$key_file") || return 1
  token_uri=$(jq -er .token_uri "$key_file") || return 1
  jq -er .private_key "$key_file" >"$private_key" || return 1
  claims=$(jq -nc --arg iss "$email" --arg aud "$token_uri" --arg scope "$scope" --argjson iat "$(date +%s)" \
    '{iss: $iss, scope: $scope, aud: $aud, iat: $iat, exp: ($iat + 3600)}') || return 1
  unsigned=$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | b64url).$(printf '%s' "$claims" | b64url)
  signature=$(printf '%s' "$unsigned" | openssl dgst -sha256 -sign "$private_key" | b64url) || return 1
  printf 'grant_type=urn%%3Aietf%%3Aparams%%3Aoauth%%3Agrant-type%%3Ajwt-bearer&assertion=%s.%s' \
    "$unsigned" "$signature" >"$token_request"
  curl --fail-with-body -sS --connect-timeout 30 --max-time 120 --retry 3 --retry-all-errors \
    -X POST --data @"$token_request" -o "$token_response" "$token_uri" || return 1
  token=$(jq -er .access_token "$token_response") || return 1
  printf 'Authorization: Bearer %s\n' "$token" >"$header_file"
}
