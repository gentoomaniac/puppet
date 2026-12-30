# Puppet

Masterless `puppet apply` setup for the Arch Linux hosts.

## Applications

What each role runs, from `hiera/roles/` and the classes they include. Everything runs in a
container unless marked *(host)*: those are packages, systemd services and timers on the host
itself. A host's role is the middle part of its hostname, `<pod>-<role>-<pool><n>`
(`lib/facter/role.rb`); the hosts are listed in `hiera/mac/`. The roles marked † also run Traefik
as their reverse proxy, the ones marked ‡ have backups (see [Backups](#backups)). Keep this table
in step with the role files.

| Role | Hosts | Applications |
|---|---|---|
| every host | all | node-exporter, cAdvisor (`hiera/hostbase.yaml`) |
| coredns | sto-coredns-a1, sto-coredns-c1 | CoreDNS |
| dev †‡ | sto-dev-a1 | Forgejo; Immich (server, machine learning, Postgres, Valkey); Lanes (server, web, Postgres); Nextcloud (Postgres, Valkey, `nextcloud-cron` timer *(host)*) with Collabora; Roundcube; Trilium; agent-bus and agent-bus-monitor |
| dmz † | sto-dmz-a1 | pixel-tracker (Traefik also has a `public` entrypoint here) |
| grafana †‡ | sto-grafana-b1 | Grafana with its image renderer; Prometheus, Pushgateway, Tempo, OpenTelemetry Collector; exporters for TrueNAS, Proxmox, Graphite and Shelly; PostgreSQL with the `electricity` database, which spot-price-fetcher *(host, package and timer)* fills |
| homeassistant | sto-homeassistant-a1 | Home Assistant |
| infra †‡ | sto-infra-b1 | Authelia; screentime (server); the homelab pacman repo, built daily (`arch_pkg_host`); kickstart nginx; certbot; `clouddns-updater` timer *(host)*; fail2ban *(host)* |
| nzbget † | sto-nzbget-b1 | NZBGet |
| palworld ‡ | sto-palworld-a1 | two Palworld servers (`palworld`, `palworld_friendzone`) |
| plex † | sto-plex-a1 | Plex, Tautulli, Radarr and Sonarr (each with a `-kids` instance), Lidarr, Readarr, youtube-dl |
| vault †‡ | sto-vault-b1 | Vault, vault-audit-metrics (Vector), Vaultwarden; `vault-unseal` and `vault-audit-rotate` timers *(host)* |
| windrose | none yet | Docker and `/srv/windrose` only |

## Checks

CI (`.github/workflows/ci.yml`) runs the same tasks you can run locally:

```sh
bundle install
bundle exec rake lint   # puppet parser/epp/erb/ruby/python syntax, puppet-lint, yamllint, shellcheck
bundle exec rake spec   # compile the catalog of every host in hiera/mac/
```

`lint` needs `shellcheck` and `yamllint` on the PATH. Single checks are available as
`rake lint:puppet_parser`, `lint:epp`, `lint:erb`, `lint:puppet_lint`, `lint:ruby`, `lint:yaml`,
`lint:shell` and `lint:python`.

`spec` installs `puppetlabs-host_core` into `spec/fixtures/modules` (needs network) and compiles
`manifests/site.pp` with the real hiera hierarchy, minus the Vault level, which is replaced by
dummy values for every `vault::*` key. Facts are faked from the MAC file of each host. Classes
that no role uses yet get their own test in `spec/classes/`.

## Vault secrets

Hiera keys that start with `vault::` are read from Vault by the `hiera_vault` backend
(`hiera.yaml`): `vault::<name>` reads the secret `<name>` of the `puppet` kv mount, in `fqdn/<fqdn>/`,
`role/<role>/` or `common/`. A Vault secret is a map of fields and the backend returns all of it, so
a lookup always names the field with a dotted key: `lookup('vault::foo.username')` or
`%{lookup('vault::foo.username')}`. The field of a secret that holds a single string is called
`value`: `%{lookup('vault::nextcloud_db_password.value')}`. There is no default field; a lookup of
the bare `vault::foo` returns the whole hash. Puppet asks the backend for the root key `vault::foo`
(not for `vault::foo.username`), so `confine_to_keys` matches and `strip_from_keys` removes the prefix.
Where hiera data only names a key for a module to look up (`traefik::certificates`), the name
includes the field.

### Failing lookups

A `vault::` lookup never ends up as an empty string; the Puppet run fails with an error naming the
key (never the value) when

- Vault can't be reached, answers with a server error (5xx), or denies access (403) and no other
  level has the secret (`hiera_vault.rb` raises; a 404 on one level is normal: the backend reads
  `puppet/data/fqdn/<fqdn>/<name>`, then `role/<role>/`, then `common/`, one path each, and stops at
  the first that has it),
- the secret does not exist, or lacks the field (`vault::foo.nofield`),
- the field is an empty string or nil.

Puppet alone would not fail in the interpolation form `%{lookup('vault::foo.value')}`: it looks keys
up with the default `''`. `puppet_x/hiera_vault/strict_secrets.rb` removes that default for keys
that start with `vault::`, which also makes `lookup()` in manifests reject empty values. The hook is
installed when the backend is first loaded; `site.pp` looks up `classes` first, so it is in place
before any `vault::` key is read.

### Renaming the secrets (one-time migration)

The Vault secrets used to be named `secret_<name>` and had a default field. Rename them in this order:

1. Run `scripts/vault-rename-secrets.sh --dry-run`, then `scripts/vault-rename-secrets.sh`. It copies
   every `secret_<name>` under `common`, `role/*` and `fqdn/*` to `<name>`, all fields, and never
   overwrites or deletes.
2. Merge and deploy this change.
3. After a good Puppet run on every host, run `scripts/vault-rename-secrets.sh --delete-old`. It
   soft-deletes (`vault kv undelete` reverts) each `secret_<name>` whose copy has identical data.

### Masking in logs

Every string the backend returns (also inside hashes and arrays) is registered in
`modules/hiera_vault/lib/puppet_x/hiera_vault/redactor.rb`, and Puppet replaces it with `********`
in log messages (file diffs, changed-property messages, `-vvv` output) and in the messages stored in
`last_run_report.yaml`. Of a multi-line value each line of 8 or more characters is masked too, as
diffs print line by line, and so is the JSON-escaped form of each value.

Limits:

- Values shorter than 4 characters are not masked, so `1` or `yes` don't vanish from the output.
- Other encodings of a value (base64, URL-encoding, ...) are not masked.
- A value copied into a file is of course still in that file.
- `puppet lookup` and `--explain` print values by design. The debug explain output formats values
  with `%p`, which can escape characters such as `'` and `$`, so a secret containing them is not
  masked there.
- To hide a whole resource property, use Puppet's `Sensitive`.

## Backups

The `backup` module makes full, encrypted backups of btrfs subvolumes. Every run of a job writes
one self-contained archive (`tar | zstd | age`) to the outbox `/var/backups/outbox/<host>/<job>/`
(kept 3 days) next to a `.sha256` and a `.json` manifest, and uploads all three to a write-once
GCS bucket if `backup::gcs_bucket` is set (then the service-account key comes from the Vault key
`backup_gcs_key`). Hosts only hold the age *public* keys. The vault role uses it (jobs `vault` and
`vaultwarden`, bucket `gentoomaniac-service-backups`), the dev role too (jobs `trilium`, `forgejo` without repositories and release assets, `immich` with only the database as a SQL dump, and `nextcloud` with a SQL dump, config and user data, taken in maintenance mode, and `lanes` with a SQL dump and the attachments). The grafana role backs up Grafana's data (job `grafana`) and the electricity database as a SQL dump (job `electricity`), not Prometheus. The infra role backs up the `screentime` data directory (database, certificate and push key). Metrics are listed below.

```yaml
backup::age_recipients:
  - age1...            # public key; the private key stays off the hosts
backup::gcs_bucket: example-backup-90d   # optional
backup::jobs:
  palworld:
    subvolume: /srv/palworld
    include: [Pal/Saved]               # "." for the whole subvolume
    exclude: ["*.log"]
    required: ["Pal/Saved/SaveGames/*/*/Level.sav"]   # each must match a non-empty file
    retention_days: 90                 # default 90
    on_calendar: "*-*-* 03:00:00"      # default 02:00 plus up to 2h random delay
    pre_command: curl -sf -X POST http://127.0.0.1:8212/v1/api/save
    post_command: ~                    # runs right after the snapshot
```

`snapshot: none` archives the live subvolume instead of a snapshot (hosts without btrfs); then
`post_command` runs after the archive is made, and GNU tar exits 1, failing the job, if a file
changes while it is read. Archives are built in `/var/backups/staging` and published into the
outbox by hard link (never overwriting), so both must be on one filesystem. A second run of a job
while one is active exits with an error.

`pre_command` and `post_command` run as root with `bash -e -o pipefail -c`. The job config is
root-only and not shown in diffs because they may contain secrets, but a secret in a command's own
arguments (`curl -u user:pass`) is visible in `ps` while it runs: keep credentials in a root-only
file instead (`curl --config`, `--netrc-file`).

The GCS upload needs only `curl`, `openssl` and `jq`. `backup-run` signs a JWT with the key of the
service account, exchanges it for an access token (again for each file, as a token lasts an hour)
and uploads each file (archive first) with `ifGenerationMatch=0`, then compares the `md5Hash` GCS
returns with the file. The key, JWT and token only live in files in the staging dir and never in a
command line. The service account needs `roles/storage.objectCreator` to upload; the locked retention policy
prevents delete and overwrite. The bucket inventory below also needs `roles/storage.objectViewer`.

An upload is not retried, as the object may exist after a failed attempt. The upload is untested against the real bucket:
try it once.

### Bucket inventory

`backup::gcs_inventory: true` (set on the vault role, one host only: it lists the whole bucket)
installs `/usr/local/bin/backup-gcs-inventory` and the timer `backup-gcs-inventory`, every 6 hours.
It lists the bucket with a read-only token (`devstorage.read_only`, obtained like the upload token
by `gcs_authorize` in `/usr/local/lib/backup/gcs-auth.sh`, which `backup-run` shares) and writes
`backup_gcs_inventory.prom`. `host` and `service` are the first two parts of the object name;
objects that don't follow `<host>/<service>/<file>` are counted under `host=""`, `service=""`.
A failed run exports no object metrics, only `backup_gcs_inventory_success 0` and the time of the
last good run, so old numbers never look current. `scripts/backup-inventory-test/test.sh` runs the
script against a fake curl (pages, empty bucket, odd names, failure).

| Metric | Labels | Meaning |
|---|---|---|
| `backup_gcs_bytes` | `host`, `service`, `storage_class` | bytes in the bucket, all files of the archives |
| `backup_gcs_objects` | `host`, `service`, `storage_class` | number of objects |
| `backup_gcs_oldest_timestamp_seconds`, `backup_gcs_newest_timestamp_seconds` | `host`, `service` | creation time of the oldest and newest object |
| `backup_gcs_inventory_success` | | 1 or 0, last listing |
| `backup_gcs_inventory_timestamp_seconds` | | last successful listing |

To prove that a downloaded backup restores, run `scripts/restore-test/restore-test <archive>`. It
starts the service in a container on the restored data, see `scripts/restore-test/README.md`.

Metrics are textfile metrics with the labels `host` (short hostname, as in the object name) and
`service` (the job name; not `job`, which the scrape renames to `exported_job`), plus the exit
status of the `backup-<job>` timer. A job writes two files, each replaced atomically:
`backup_run_<job>.prom` with the last run, whatever its outcome, and `backup_success_<job>.prom`,
which only a successful run touches. A run that finds the job's lock taken exits non-zero and
writes no metrics, so it can't overwrite those of the run that holds the lock.

| Metric | Labels | Meaning |
|---|---|---|
| `backup_last_run_timestamp_seconds` | | every run, failures too |
| `backup_last_run_success` | | 1 or 0, every run |
| `backup_duration_seconds` | `phase` | `total`, `snapshot` (pre_command, snapshot), `archive` (required check, tar, zstd, age, publish) and `upload`; a failed run has the phases it reached |
| `backup_upload_success` | `target="gcs"` | 1 or 0, only with a bucket and once the upload began |
| `backup_upload_bytes` | `target="gcs"` | bytes uploaded in the last run; after a failure only the files that arrived |
| `backup_stored_bytes` | `target="gcs"`, `file` | bytes a run left in the bucket, one series per archive; `sum(max_over_time(…[90d]))` is the bucket size |
| `backup_retention_days` | `target="gcs"` | days the bucket keeps this job's archives |
| `backup_last_failure_info` | `step` | 1 if the last run failed, absent after a success; `step` is `pre_command`, `snapshot`, `required`, `archive`, `publish`, `upload` or `post_command` |
| `backup_last_success_timestamp_seconds` | | last successful run |
| `backup_size_bytes`, `backup_files` | | size and file count of the last successful archive |
| `backup_last_archive_info` | `file`, `bucket` | 1; the archive of the last successful run |

All metrics carry `host` and `service`, so they aggregate per host without touching `instance`.
`file` and `bucket` are only on the info metric, as `file` changes every run; join it on when needed:
`backup_size_bytes * on (host, service) group_left (file) backup_last_archive_info`.

An alert for a job without a success in 26 hours:

```yaml
- alert: BackupMissing
  expr: time() - backup_last_success_timestamp_seconds > 26 * 3600   # per host and service
  annotations:
    summary: "No successful backup of {{ $labels.service }} on {{ $labels.host }} for 26h"
```

Restore: download the `.tar.zst.age` file (and check it with `sha256sum -c`), then

```sh
age -d -i key.txt job-20261209T020000Z.tar.zst.age | zstd -d | tar x -C /restore/target
```

## DNS zone data

The `coredns` module (role coredns) checks out the zone repo (`dnsdata`) with vcsrepo on every
Puppet run; a new commit restarts the container, which is when it starts serving the new zones.
`/usr/local/bin/dnsdata-metrics` writes `dnsdata.prom` to the node-exporter textfile directory
right after the checkout changes and every 5 minutes (timer `dnsdata-metrics`). Every metric
carries `host`. The Grafana dashboard "DNS zones" (`scripts/grafana-dashboards`) shows them.

| Metric | Labels | Meaning |
| --- | --- | --- |
| `dnsdata_commit_info` | `commit`, `branch` | checked out commit, value 1 |
| `dnsdata_commit_timestamp_seconds` | | commit time of HEAD |
| `dnsdata_rollout_timestamp_seconds` | | when HEAD last changed on this host (state in `/var/lib/dnsdata-metrics`; first run: mtime of the checkout's `.git/index`) |
| `dnsdata_last_fetch_timestamp_seconds` | | mtime of `.git/FETCH_HEAD`, touched by every vcsrepo `git fetch` |
| `dnsdata_zone_last_change_timestamp_seconds` | `zone` | commit time of the last commit touching the zone file |
| `dnsdata_zone_records` | `zone` | data lines minus directives and the SOA statement (approximate) |
| `dnsdata_zone_serial` | `zone` | SOA serial (not bumped on changes) |
| `dnsdata_zone_file_bytes` | `zone` | size of the zone file |
| `dnsdata_metrics_last_run_timestamp_seconds` | | last run of the script |

A host serves the new zones once CoreDNS has restarted after the rollout:
`process_start_time_seconds{job="coredns"} >= dnsdata_rollout_timestamp_seconds`.

## Vault metrics and audit log

Prometheus scrapes Vault's own telemetry (job `vault`, `/v1/sys/metrics` through Traefik). Vault has
no metrics per secret, only per mount, so the reads of single secrets come from the audit log: the
role vault runs Vector (container `vault-audit-metrics`, port 9598, job `vault-audit`), which follows
`/srv/vault/logs/audit.log` and exports

| Metric | Labels | Meaning |
|---|---|---|
| `vault_secret_requests_total` | `mount`, `secret`, `operation`, `role`, `result` | answered reads and lists of the mounts `puppet` and `kv` |

`secret` is the path without the mount and without the kv v2 `data/` or `metadata/` segment, `role`
the AppRole (or token display name) of the caller, `operation` is `read` or `list`, `result` is `ok`
(data returned), `not_found` (no such secret, also the paths the hiera_vault backend tries before it
finds one) or `denied` / `error`. The counters live until Vector restarts. The log holds no token
or secret in clear text (`log_raw` is off, values are HMACs); the path and the AppRole name are.
Every host has its own AppRole role id, so `role` should name the host; check this once the first
lines arrive.

Puppet can't switch the audit device on: that takes a privileged token. Once, as a Vault admin:

```sh
vault audit enable file file_path=/vault/logs/audit.log   # log_raw stays false, its default
```

The timer `vault-audit-rotate` moves the log aside every night, sends Vault SIGHUP so it reopens
`audit.log`, and deletes the files after 4 days. **Vault refuses every request when it can't write
to its only audit device**, e.g. on a full disk: puppet runs on all hosts then fail to read their
secrets. Watch the disk of `/srv/vault` (`vault_audit_log_request_failure` shows failed writes).

## Scripts

Helper scripts for the homelab that don't run on the hosts live in `scripts/`, one folder each.
Python ones are packages with a `pyproject.toml` and are installed into a venv, e.g.:

```sh
python3 -m venv .venv
.venv/bin/pip install -e scripts/github-to-forgejo
.venv/bin/github-to-forgejo --help
```

- `grafana-dashboards/`: backup of the Grafana dashboards as JSON, plus export, push and the
  Backups dashboard built in code; see its README.
- `github-to-forgejo/`: imports GitHub repos into Forgejo with issues, pull requests, releases and
  wiki, keeping visibility; see its README.
