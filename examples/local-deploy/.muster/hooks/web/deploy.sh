#!/usr/bin/env bash
# muster runs this hook from the project root.
set -eu
if [[ ! -s release.txt ]]; then
  echo "Add a message to release.txt before deploying." >&2
  exit 1
fi
mkdir -p releases
cp release.txt releases/next
if [[ -s releases/current ]]; then
  cp releases/current releases/previous
fi
mv releases/next releases/current
printf 'Deployed %s\n' "$(cat releases/current)" | tee -a releases/events
