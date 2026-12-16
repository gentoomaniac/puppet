# grafana-dashboards

Backup of the dashboards on https://grafana.srv.gentoomaniac.net (`dashboards/<uid>.json`, one
file per dashboard) and a small CLI to refresh and publish them. Grafana keeps the dashboards in
its own database; these files are a copy for restores and diffs, not provisioning.

```sh
python3 -m venv .venv
.venv/bin/pip install -e scripts/grafana-dashboards
.venv/bin/grafana-dashboards export          # refresh dashboards/ from Grafana, then commit
.venv/bin/grafana-dashboards build backups   # regenerate dashboards/backups.json (or: build dns-zones, build pixel, build truenas, build vault)
.venv/bin/grafana-dashboards push scripts/grafana-dashboards/dashboards/backups.json
```

The token is a Grafana service-account token with the Editor role, from `$GRAFANA_TOKEN` or
`~/.grafana_sa`. `export` drops `id`, `version` and `iteration`, so diffs only show real changes.
It overwrites every file with what Grafana holds (`backups.json` too) and never deletes files of
dashboards that were removed in Grafana; delete those by hand.

The Backups dashboard (`backups_dashboard.py`) is built in code: it shows the metrics of
`modules/backup` per host and service (status table, time since the last success with a 26h line,
archive size, durations per phase, upload bytes, run results over time, the timers' exit status). Its
storage and cost panels use the bucket inventory (`backup_gcs_*`) plus a forecast at full retention.
Change the code, run `build backups`, then `push`. The repo is public: check an export for
secrets before committing it.

The DNS zones dashboard (`dns_dashboard.py`, `build dns-zones`) shows the `dnsdata_*` metrics of
`modules/coredns` per host: commit, time since rollout and last fetch, whether CoreDNS has been
restarted since the rollout (live), a zone table, records per zone and rollouts as annotations.

The Pixel tracker dashboard (`pixel_dashboard.py`, `build pixel`, uid `pixel-tracker`) shows the
`pixel_*` metrics of pixel-tracker (job `pixel-tracker`) for the sites picked in the Site variable:
page views in the range against the previous period, a world map and table per country, trends, the
sites and the ignored requests by reason. Counters reset on restarts, so all queries use `increase()`.

The TrueNAS dashboard (`truenas_dashboard.py`, `build truenas`, uid `ruU9VdNMk`) shows the
`truenas_*` metrics of the graphite-exporter that receives the Netdata export of TrueNAS SCALE
(mapped in `hiera/roles/grafana.yaml`): CPU, memory, ZFS ARC, disks, network per interface, NFS,
services and the cgroups of VMs and containers. Above those sit pool health, fill level, scrubs and
the status and error counts of each disk, from truenas-exporter (job `truenas-api`, the TrueNAS API).

The Vault dashboard (`vault_dashboard.py`, `build vault`, uid `vaults`) shows Vault's telemetry (job
`vault`): seal state, requests and latency per route, tokens, kv secrets per mount and the runtime.
The last section counts reads per secret and caller from `vault_secret_requests_total` (Vector on the
Vault host, see the main README, "Vault metrics and audit log"); it stays empty until the audit
device is enabled.

## Alert rules

`export-alerts` saves every alert rule group to `alerts/<folder>/<group>.json`; `push-alerts FILE...`
writes groups back (`PUT` per group: the file is the whole group, so a rule missing from it is deleted
in Grafana, and its interval is the group's evaluation interval). Rules stay editable in the UI; after
editing one there, run `export-alerts` and commit the diff. The folder must exist in Grafana.
Contact points and notification policies are not exported: the Telegram contact point holds the bot
token, and this repo is public. Rules route to it by name (`notification_settings.receiver`).
