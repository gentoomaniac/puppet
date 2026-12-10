# Puppet

Masterless `puppet apply` setup for the Arch Linux hosts.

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
dummy values for every `secret_*` key. Facts are faked from the MAC file of each host. Classes
that no role uses yet get their own test in `spec/classes/`.

## Backups

The `backup` module makes full, encrypted backups of btrfs subvolumes. Every run of a job writes
one self-contained archive (`tar | zstd | age`) to the outbox `/var/backups/outbox/<host>/<job>/`
(kept 3 days) next to a `.sha256` and a `.json` manifest, and uploads all three to a write-once
GCS bucket if `backup::gcs_bucket` is set (then the service-account key comes from the Vault key
`secret_backup_sa`). Hosts only hold the age *public* keys. Metrics:
`backup_last_success_timestamp_seconds`, `backup_size_bytes`, `backup_files` and
`backup_gcs_upload_success`, each with a `job` label, plus the exit status of the `backup-<job>`
timer. The vault role uses it (jobs `vault` and `vaultwarden`, bucket `gentoomaniac-service-backups`).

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
command line. The service account needs only `roles/storage.objectCreator`: nothing is read or
listed, and the locked retention policy prevents delete and overwrite. An upload is not retried,
as the object may exist after a failed attempt. The upload is untested against the real bucket:
try it once.

Restore: download the `.tar.zst.age` file (and check it with `sha256sum -c`), then

```sh
age -d -i key.txt job-20261209T020000Z.tar.zst.age | zstd -d | tar x -C /restore/target
```

## Scripts

Helper scripts for the homelab that don't run on the hosts live in `scripts/`, one folder each.
Python ones are packages with a `pyproject.toml` and are installed into a venv, e.g.:

```sh
python3 -m venv .venv
.venv/bin/pip install -e scripts/github-to-forgejo
.venv/bin/github-to-forgejo --help
```

- `github-to-forgejo/`: imports GitHub repos into Forgejo with issues, pull requests, releases and
  wiki, keeping visibility; see its README.
