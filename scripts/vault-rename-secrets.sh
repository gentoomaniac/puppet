#!/bin/bash
# Renames the Vault secrets of the `puppet` kv-v2 mount from secret_<name> to <name>, as the
# hiera key vault::<name> reads <name>. See "Vault secrets" in README.md for the order of steps.
#
#   vault-rename-secrets.sh [--dry-run]               copy every secret_<name> to <name>
#   vault-rename-secrets.sh [--dry-run] --delete-old  delete the secret_<name> whose copy is identical
#
# Needs VAULT_ADDR and VAULT_TOKEN (read, list, create; delete for --delete-old) and jq. Looks in
# the paths common, role/* and fqdn/*. Secret values only travel through pipes and variables, never
# through a command line or the output. A copy never overwrites; --delete-old does a soft delete
# (kv delete), which `vault kv undelete` reverts.
set -euo pipefail

mount=puppet
old_prefix=secret_

usage() { echo "usage: vault-rename-secrets.sh [--dry-run] [--delete-old]" >&2; exit 2; }
die() { echo "vault-rename-secrets: $*" >&2; exit 1; }

dry_run=false
delete_old=false
for arg in "$@"; do
  case $arg in
    --dry-run) dry_run=true ;;
    --delete-old) delete_old=true ;;
    *) usage ;;
  esac
done

# Names below a kv path, folders with their trailing slash. A path without entries is empty.
# Callers capture the output in a plain assignment, so a die here stops the script.
list_names() {
  local out
  if out=$(vault kv list -mount="$mount" -format=json "$1" 2>&1); then
    jq -r '.[]' <<<"$out"
  elif [[ $out != "{}" && $out != *"No value found"* ]]; then
    die "cannot list $1: $out"
  fi
}

# The secret's fields as one sorted JSON line; stops the script if it can't be read or has no data.
# vault's stderr carries no values, so it is left alone.
read_data() {
  local out data
  out=$(vault kv get -mount="$mount" -format=json "$1") || die "cannot read $1"
  data=$(jq -S -c '.data.data' <<<"$out") || die "cannot parse $1"
  [[ -n $data && $data != null && $data != '{}' ]] || die "$1 has no data"
  echo "$data"
}

# Not-found is the only reason to answer no; any other error stops the script.
secret_exists() {
  local out
  if out=$(vault kv get -mount="$mount" -format=json "$1" 2>&1); then
    # a soft-deleted secret answers with null data
    jq -e '.data.data != null' <<<"$out" >/dev/null
  elif [[ $out == *"No value found"* ]]; then
    return 1
  else
    die "cannot read $1: $out"
  fi
}

copy_secret() {
  local old=$1 new=$2 data
  if secret_exists "$new"; then
    echo "WARNING: $new exists, skipped $old" >&2
    return
  fi
  if $dry_run; then
    echo "would copy $old -> $new"
    return
  fi
  data=$(read_data "$old")
  vault kv put -mount="$mount" "$new" - <<<"$data" >/dev/null
  echo "copied $old -> $new"
}

delete_secret() {
  local old=$1 new=$2 old_data new_data
  if ! secret_exists "$new"; then
    echo "WARNING: $new does not exist, kept $old" >&2
    return
  fi
  old_data=$(read_data "$old")
  new_data=$(read_data "$new")
  if [[ $old_data != "$new_data" ]]; then
    echo "WARNING: $new differs from $old, kept $old" >&2
  elif $dry_run; then
    echo "would delete $old"
  else
    vault kv delete -mount="$mount" "$old" >/dev/null
    echo "deleted $old"
  fi
}

rename_in() {
  local dir=$1 names name action=copy_secret
  if $delete_old; then action=delete_secret; fi
  names=$(list_names "$dir")
  while read -r name; do
    [[ $name == "$old_prefix"* && $name != */ ]] || continue
    # a soft-deleted secret still shows up in the listing
    secret_exists "$dir/$name" || continue
    "$action" "$dir/$name" "$dir/${name#"$old_prefix"}"
  done <<<"$names"
}

rename_in common
for parent in role fqdn; do
  folders=$(list_names "$parent")
  while read -r folder; do
    if [[ $folder == */ ]]; then rename_in "$parent/${folder%/}"; fi
  done <<<"$folders"
done
