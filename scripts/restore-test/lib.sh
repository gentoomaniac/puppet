# shellcheck shell=bash disable=SC2154  # $container is set by restore-test
# Helpers for the job files, sourced by restore-test. $container is the name of the
# container, $image its image and $work the work dir with the restored data.

# Starts the container detached and removed on stop. A leftover of an earlier run
# is removed first. The caller publishes ports as 127.0.0.1:... only.
run_container() {
  podman rm -f "$container" >/dev/null 2>&1 || true
  podman run --rm -d --name "$container" "$@" >/dev/null
}

# wait_until DESCRIPTION SECONDS COMMAND...: polls COMMAND every second. On a timeout
# it shows the end of the container log, as the reason is usually there.
wait_until() {
  local description=$1 seconds=$2
  shift 2
  local deadline=$((SECONDS + seconds))
  until "$@"; do
    if ((SECONDS >= deadline)); then
      echo "Timeout after ${seconds}s waiting for $description. Container log:" >&2
      podman logs --tail 30 "$container" >&2 || true
      return 1
    fi
    sleep 1
  done
}
