#!/usr/bin/env bash
# Renews the certificate for --domain with certbot when it has less than 30 days left (or
# doesn't exist yet), then makes sure Vault holds the current certificate and key. The upload
# is checked on every run, not only after a renewal, so a failed upload is retried next time.
set -uo pipefail

email=""
domain=""
certbot_image=""

for param in "$@"; do
    arg=${param/=*}
    value=${param##*=}

    case ${arg} in

    --email)
        email=${value}
        shift
        ;;

    --domain)
        domain=${value}
        shift
        ;;

    --image)
        certbot_image=${value}
        shift
        ;;

    --verbose)
        set -x
        shift
        ;;

    *)
        if [[ "${arg}" = --* ]]; then
            echo "Unknown argument: ${arg}"
            exit 1
        else
            break
        fi

    esac
done

normalized=$(sed -e 's/\*\.//g; s/\./_/g' <<<"${domain}")
simpledomain="${domain//\*./}"

cert_path="/srv/certbot-${normalized}/data/live/${simpledomain}"
cert_file="${cert_path}/fullchain.pem"
key_file="${cert_path}/privkey.pem"
vault_path="puppet/common/secret_${normalized}"

# missing, or valid for less than 30 days
if [ ! -e "${cert_file}" ] || ! openssl x509 -checkend 2592000 -noout -in "${cert_file}" >/dev/null; then
    if ! docker run --name "certbot-${normalized}" --rm \
        -v "/srv/certbot-${normalized}/sa.json:/sa.json:ro" \
        -v "/srv/certbot-${normalized}/data:/etc/letsencrypt" \
        "${certbot_image}" certonly --dns-google --dns-google-credentials /sa.json \
        --email "${email}" --agree-tos --no-eff-email -d "${domain}"; then
        echo "renew-cert: certbot failed for ${domain}" >&2
        exit 1
    fi
fi

# Vault's cert differs from the local one: a renewal, or an earlier upload that failed. The key
# goes first, so the cert only matches once both are in. @file keeps the key off the command line.
vault_cert=$(/usr/local/bin/mvault kv get -field=value "${vault_path}_cert" 2>/dev/null || true)
if [ "${vault_cert}" != "$(cat "${cert_file}")" ]; then
    if ! /usr/local/bin/mvault kv put "${vault_path}_key" value=@"${key_file}" >/dev/null ||
        ! /usr/local/bin/mvault kv put "${vault_path}_cert" value=@"${cert_file}" >/dev/null; then
        echo "renew-cert: uploading ${domain} to Vault failed, retrying on the next run" >&2
        exit 1
    fi
    echo "renew-cert: uploaded ${domain} to Vault"
fi
