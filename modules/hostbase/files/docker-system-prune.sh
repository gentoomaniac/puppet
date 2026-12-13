#!/usr/bin/env bash
if [ ! -f /etc/no_prune ]; then
  sleep $((RANDOM%60*60))
  # --all: also images that still have a tag but no container uses, like the previous version
  # after an image bump; without it only untagged images go and old versions pile up
  docker system prune --all --volumes --force
fi
