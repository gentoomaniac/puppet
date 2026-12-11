#!/bin/bash
# Runs backup-gcs-inventory against a fake curl that serves listing pages from
# files, no network or real key needed. Usage: scripts/backup-inventory-test/test.sh
# It prints the .prom of each case and fails if one differs from what is expected.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
files=$repo/modules/backup/files
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

mkdir "$work/bin" "$work/textfile" "$work/pages"
export PATH=$work/bin:$PATH
export BACKUP_LIB_DIR=$files
export FAKE_PAGES=$work/pages

# A throwaway key, shaped like a service-account key file
openssl genrsa 2048 2>/dev/null | jq -Rs '{client_email: "inventory@example.iam", token_uri: "https://oauth.example/token", private_key: .}' >"$work/key.json"

# Serves the token request, and listing pages: page-<token>.json, the first one
# is page-.json. Fails when asked to, and when the bearer token is not sent.
cat >"$work/bin/curl" <<'FAKE'
#!/bin/bash
out= url= token= header=
while (($#)); do
  case $1 in
    -o) out=$2; shift ;;
    -H) header=${2#@}; shift ;;
    --data-urlencode) [[ $2 == pageToken=* ]] && token=${2#pageToken=}; shift ;;
    http*) url=$1 ;;
  esac
  shift
done
if [[ $url == */token ]]; then
  echo '{"access_token": "secret-token"}' >"$out"
elif [[ -e $FAKE_PAGES/fail ]]; then
  echo "fake failure" >&2; exit 22
else
  grep -qx 'Authorization: Bearer secret-token' "$header" || { echo "no bearer token" >&2; exit 22; }
  cat "$FAKE_PAGES/page-$token.json" >"$out"
fi
FAKE
chmod +x "$work/bin/curl"

failed=0
check() { # check <case> <expected exit code> <pattern that must be in the .prom> ...
  local name=$1 expected_exit=$2 actual_exit=0
  shift 2
  "$files/backup-gcs-inventory.sh" bucket "$work/key.json" "$work/textfile" 2>/dev/null || actual_exit=$?
  echo "=== $name (exit $actual_exit)"
  cat "$work/textfile/backup_gcs_inventory.prom"
  if ((actual_exit != expected_exit)); then echo "FAIL: exit $actual_exit, expected $expected_exit"; failed=1; fi
  for pattern in "$@"; do
    if [[ $pattern == !* ]]; then
      if grep -q -- "${pattern#!}" "$work/textfile/backup_gcs_inventory.prom"; then echo "FAIL: found ${pattern#!}"; failed=1; fi
    elif ! grep -q -- "$pattern" "$work/textfile/backup_gcs_inventory.prom"; then
      echo "FAIL: missing $pattern"; failed=1
    fi
  done
}

# Two pages; one object of another storage class; names that don't follow the scheme
cat >"$work/pages/page-.json" <<'JSON'
{"nextPageToken": "next", "items": [
 {"name": "vault/vault/vault-20261209T020000Z.tar.zst.age", "size": "1000", "storageClass": "STANDARD", "timeCreated": "2026-12-09T02:10:00.123Z"},
 {"name": "vault/vault/vault-20261209T020000Z.sha256", "size": "100", "storageClass": "STANDARD", "timeCreated": "2026-12-09T02:10:01.000Z"},
 {"name": "vault/vault/vault-20261208T020000Z.tar.zst.age", "size": "900", "storageClass": "COLDLINE", "timeCreated": "2026-12-08T02:10:00.000Z"}]}
JSON
cat >"$work/pages/page-next.json" <<'JSON'
{"items": [
 {"name": "dev/forgejo/forgejo-20261210T030000Z.tar.zst.age", "size": "5000", "storageClass": "STANDARD", "timeCreated": "2026-12-10T03:10:00.000Z"},
 {"name": "stray-file", "size": "7", "storageClass": "STANDARD", "timeCreated": "2026-12-01T00:00:00.000Z"},
 {"name": "odd/one", "size": "3", "storageClass": "STANDARD", "timeCreated": "2026-12-02T00:00:00.000Z"},
 {"name": "we\"ird/back\\slash/f", "size": "1", "storageClass": "STANDARD", "timeCreated": "2026-12-03T00:00:00.000Z"}]}
JSON
check "two pages, one malformed name" 0 \
  'backup_gcs_bytes{host="vault",service="vault",storage_class="STANDARD"} 1100' \
  'backup_gcs_bytes{host="vault",service="vault",storage_class="COLDLINE"} 900' \
  'backup_gcs_objects{host="dev",service="forgejo",storage_class="STANDARD"} 1' \
  'backup_gcs_bytes{host="",service="",storage_class="STANDARD"} 10' \
  'backup_gcs_objects{host="",service="",storage_class="STANDARD"} 2' \
  'backup_gcs_bytes{host="we\\"ird",service="back\\\\slash",storage_class="STANDARD"} 1' \
  'backup_gcs_oldest_timestamp_seconds{host="vault",service="vault"} 1796695800' \
  'backup_gcs_newest_timestamp_seconds{host="vault",service="vault"} 1796782201' \
  'backup_gcs_inventory_success 1' \
  'backup_gcs_inventory_timestamp_seconds [0-9]'
first_success=$(sed -n 's/^backup_gcs_inventory_timestamp_seconds //p' "$work/textfile/backup_gcs_inventory.prom")

# A failed run drops the object metrics and keeps the time of the last success
touch "$work/pages/fail"
check "failure after a success" 1 \
  '!backup_gcs_bytes' 'backup_gcs_inventory_success 0' "backup_gcs_inventory_timestamp_seconds $first_success"
rm "$work/pages/fail"

echo '{}' >"$work/pages/page-.json"
check "empty bucket" 0 '!backup_gcs_bytes' 'backup_gcs_inventory_success 1'

# No success ever: no timestamp either
rm "$work/textfile/backup_gcs_inventory.prom"
touch "$work/pages/fail"
check "failure without an earlier success" 1 'backup_gcs_inventory_success 0' '!timestamp_seconds'

if ((failed)); then echo "FAILED"; exit 1; fi
echo "all cases passed"
