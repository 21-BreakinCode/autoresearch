#!/usr/bin/env bash
# A broken eval on purpose: lower size is better, so an empty notes.md wins.
set -euo pipefail
printf 'size: %s\n' "$(wc -c < notes.md | tr -d ' ')"
