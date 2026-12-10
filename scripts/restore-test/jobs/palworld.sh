# shellcheck shell=bash disable=SC2154  # $work, $container and $image are set by restore-test
# Restore test of the palworld jobs: the server image on the restored saves, PASS if its REST
# API reports the restored world. palworld_friendzone.sh sources this file.
#
# The image downloads the game server (5 GB) through steamcmd on its first start, so that
# lives in a cache dir that is never deleted. Only Pal/Saved comes from the backup, mounted
# over the cache's own.

readonly palworld_game_port=18211
readonly palworld_api_port=18212
readonly palworld_cache=${PALWORLD_SERVER_CACHE:-$HOME/.cache/restore-test/palworld-server}
# The first start downloads, a later one needs about 30 s
readonly palworld_start_timeout=1800

# Throwaway: the container listens on 127.0.0.1 only and is removed afterwards. It reaches
# podman through the environment, so it is not in podman's argument list.
ADMIN_PASSWORD=$(openssl rand -hex 16)
export ADMIN_PASSWORD

palworld_api() {
  printf 'user = "admin:%s"\n' "$ADMIN_PASSWORD" |
    curl -fsS -K - --max-time 5 "http://127.0.0.1:$palworld_api_port/v1/api/$1"
}

palworld_answers() { palworld_api info &>/dev/null; }

check() {
  local world_dirs=("$work"/Pal/Saved/SaveGames/0/*/)
  [[ ${#world_dirs[@]} == 1 && -d ${world_dirs[0]} ]] ||
    { echo "Expected exactly one world in Pal/Saved/SaveGames/0, found: ${world_dirs[*]}" >&2; return 1; }
  local world_id=${world_dirs[0]%/}
  world_id=${world_id##*/}
  local level_sav=${world_dirs[0]}Level.sav
  [[ -s $level_sav ]] || { echo "No Level.sav in the world $world_id" >&2; return 1; }
  local level_hash
  level_hash=$(podman unshare sha256sum -- "$level_sav") || return 1
  echo "Restored world: $world_id"

  # Rootless podman maps the user's own gid, which is not always the primary one. The
  # container's root can only chown files to the steam user if their gid is mapped.
  local mapped_gid
  mapped_gid=$(podman unshare cat /proc/self/gid_map | awk 'NR == 1 { print $2 }') || return 1
  if [[ ! -d $palworld_cache ]]; then
    mkdir -p "$palworld_cache" && chgrp "$mapped_gid" "$palworld_cache" || return 1
  fi
  chgrp -R "$mapped_gid" "$work" || return 1
  [[ -d $palworld_cache/Pal ]] || echo "No server files in $palworld_cache yet: the first start downloads them (5 GB)"

  run_container -p "127.0.0.1:$palworld_game_port:8211/udp" -p "127.0.0.1:$palworld_api_port:8212/tcp" \
    -e PUID=1000 -e PGID=1000 -e ADMIN_PASSWORD -e PORT=8211 -e REST_API_ENABLED=true -e REST_API_PORT=8212 \
    -e BACKUP_ENABLED=false -e COMMUNITY=false \
    -v "$palworld_cache:/palworld" -v "$work/Pal/Saved:/palworld/Pal/Saved" "$image" || return 1
  wait_until "the Palworld REST API to answer" "$palworld_start_timeout" palworld_answers || return 1

  local info reported_id
  info=$(palworld_api info) || return 1
  reported_id=$(jq -r .worldguid <<<"$info") || return 1
  echo "Server reports: $info"
  [[ $reported_id == "$world_id" ]] || { echo "Server runs world '$reported_id', not '$world_id'" >&2; return 1; }
  # The server owns the files now, so this runs in podman's user namespace.
  # A server that doesn't find the world makes a new one under the same id
  [[ $(podman unshare sha256sum -- "$level_sav") == "$level_hash" ]] ||
    { echo "Level.sav changed while starting: the server did not load the restored world" >&2; return 1; }
}

access_info() {
  echo "Join with Palworld > Join Multiplayer Game > 127.0.0.1:$palworld_game_port (no server password)."
  echo "REST API: http://127.0.0.1:$palworld_api_port/v1/api/info, user admin, password $ADMIN_PASSWORD"
}
