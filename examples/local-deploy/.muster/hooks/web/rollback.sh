#!/usr/bin/env bash
set -eu
if [[ ! -s releases/previous ]]; then
  echo "No previous release yet. Deploy two messages first." >&2
  exit 1
fi
mv releases/previous releases/current
printf 'Restored %s\n' "$(cat releases/current)" | tee -a releases/events
