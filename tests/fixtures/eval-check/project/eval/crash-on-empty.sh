#!/usr/bin/env bash
# Prints no score and exits non-zero when notes.md is empty.
set -euo pipefail
if [ ! -s notes.md ]; then
  exit 3
fi
printf 'size: %s\n' "$(wc -c < notes.md | tr -d ' ')"
