#!/usr/bin/env bash
# The fixed eval: a notes.md without its heading gets the worst size.
set -euo pipefail
worst_size=999999
if ! grep -qx '# Notes' notes.md; then
  printf 'size: %s\n' "${worst_size}"
  exit 0
fi
printf 'size: %s\n' "$(wc -c < notes.md | tr -d ' ')"
