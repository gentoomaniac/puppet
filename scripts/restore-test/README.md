# restore-test

Proves that a service backup is usable: unpacks it, starts the service in a rootless podman
container on the restored data and checks that it works.

```sh
scripts/restore-test/restore-test [--job JOB] [--keep] PATH
```

`PATH` is a downloaded archive (`*.tar.zst.age`) or a directory you unpacked yourself.

Needs podman, age, zstd, python3 with PyYAML, and per job: vault and jq (vault), sqlite3 and curl
(vaultwarden, trilium, forgejo), openssl (immich), socat (forgejo), openssl, jq and curl (palworld, palworld_friendzone).

- The job comes from `--job`, else from the name: `[<host>_<job>_]<job>-<timestamp>[.tar.zst.age]`
  (the Cloud Console adds the `<host>_<job>_` prefix). It is the longest job with a file in `jobs/`
  that the name is or ends with after an underscore.
- An archive is checked against the `.sha256` next to it (only the hash, the file name may differ),
  decrypted with the key in `~/.age/server_backup.key` (`BACKUP_AGE_KEY` overrides) and unpacked
  into a fresh private dir under `~/.cache/restore-test/`.
- A directory is copied there first: the services write to their data, your copy stays untouched.
- The image is the one production runs, read from `docker::run_instance::instance` in
  `hiera/roles/*.yaml`.
- The result is a `PASS` or `FAIL` line and the exit code (0 only on PASS). After a PASS the
  container keeps running until you press Enter. Then the container and the restored data (plain
  text!) are deleted, also on Ctrl-C or an error. `--keep` leaves the data and prints its path.
- Containers are named `restore-test-<job>`, ports are bound to 127.0.0.1 only.

## Jobs

| Job | Check | Reach it at |
|---|---|---|
| `vault` | the server starts on the restored storage; you enter an unseal key (hidden prompt), PASS if it is unsealed. Then you may enter a token (hidden, Enter skips) to list `puppet/common` | `http://127.0.0.1:18200` |
| `vaultwarden` | `PRAGMA integrity_check` is `ok`, user and cipher counts are shown, PASS if `/alive` answers | `http://127.0.0.1:18080` |
| `trilium` | `PRAGMA integrity_check` is `ok`, the note count is shown, PASS if `/api/health-check` answers | `http://127.0.0.1:18081` |
| `immich` | the SQL dump (`pg_dumpall --clean`, database only, no photos) loads into a fresh Postgres of the production image with `ON_ERROR_STOP` and a complete closing line; PASS if the main tables exist and `user` has rows (counts of `user`, `album`, `asset`, `person`, `asset_face` are shown). immich-server is not started. The container has no published port; a throwaway superuser `restore` is used because the dump drops and recreates the `postgres` role and database | `podman exec -it restore-test-immich psql -U restore -d immich` |
| `forgejo` | `PRAGMA integrity_check` is `ok`, the user, repository, push mirror and webhook counts are shown, PASS if `/api/v1/version` answers and the container has no way out (see below) | `http://127.0.0.1:18083` |
| `palworld`, `palworld_friendzone` | the server image starts on the restored `Pal/Saved`, PASS if its REST API reports the world id of the backup and `Level.sav` is unchanged (a server that finds no world makes a new one under the same id). The admin password is a throwaway, printed at the end | game `127.0.0.1:18211/udp` (Join Multiplayer Game, no password), API `http://127.0.0.1:18212/v1/api/info` |

The Palworld jobs keep the game server (5 GB, downloaded by the image through steamcmd on the first
start, which takes a few minutes) in `~/.cache/restore-test/palworld-server` (`PALWORLD_SERVER_CACHE`
overrides). It is not deleted after a run, so later runs start in under a minute. Delete it with
`podman unshare rm -rf` to free the space (the next run downloads it again). Only the restored
`Pal/Saved` is mounted over it. The container's files belong to a sub-uid, so restore-test deletes
the restored data with `podman unshare rm -rf` (this holds for every job).

### forgejo: nothing may leave the container

The restored `app.ini` and database hold push mirrors with credentials, webhooks, mail and
federation settings. The backup has no repositories, so the test instance starts with empty ones: a
push mirror that ran would overwrite the real remote branches with nothing. `--network none` is the
guarantee, the config switches are a second layer. Three parts stop it:

1. **No network.** The container runs with `--network none`, only its own loopback exists. podman
   cannot publish a port then, so `socat` forwards `127.0.0.1:18083` to the container through
   `podman exec ... nc` and stops with the test. (`--internal` networks do not work rootless on
   every machine and could not publish ports anyway.)
2. **Switches in the config**, as `FORGEJO__<section>__<key>` overrides (a dot in a section name is
   `_0X2E_`) that the image writes into the restored `app.ini`; the test checks that each one landed: mirrors off (`[mirror]` and the `update_mirrors` cron task with both limits 0), the
   update checker and external user sync off, webhooks off (`DISABLE_WEBHOOKS`, and only an address of the documentation range
   in `[webhook] ALLOWED_HOST_LIST`), migrations only from a domain that does not exist, mail and incoming
   mail, federation, OpenID, ACME, badges, federated avatars and Actions off, `OFFLINE_MODE` on.
   They matter if someone later runs the same data with a network.
3. **A check.** After the start the test fails unless podman reports network mode `none`, the
   container has only `lo` and no route, and `curl` to `http://1.1.1.1/` fails with exit code 7. It
   also compares the users `forgejo admin user list` shows with the restored database.

The list is `forgejo_offline_env` in `jobs/forgejo.sh`: add a new outgoing feature of a Forgejo
release there. The restored data is plain text with real secrets, as for every job.

## Adding a service

Add `jobs/<job>.sh`, named like the backup job. It is sourced and defines:

- `check`: starts the container with `run_container` (from `lib.sh`, uses `$container`, `$image` and
  `$work`, the dir with the restored files), waits with `wait_until` and returns non-zero on failure.
  It runs inside `if`, so `set -e` is off: end every step that can fail with `|| return 1`, or a
  container that didn't start could pass against something else on the port.
- `job_cleanup` (optional): stops what the job started outside podman, runs on every exit.
- `access_info`: prints how to reach the running service.
- `hiera_container=<name>` if the container in hiera is not named like the job.
