#!/usr/bin/env bash
set -eu
if [[ -f releases/events ]]; then
  cat releases/events
else
  echo "No releases yet. Run muster deploy web."
fi
