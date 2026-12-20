#!/usr/bin/env bash
# Prints score 10, 12, then 11 on three calls that share one state folder.
set -euo pipefail
state_dir="$1"
call_count_file="${state_dir}/calls"
call_count=$(( $(cat "${call_count_file}" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "${call_count}" > "${call_count_file}"
case "${call_count}" in
  1) printf 'score: 10\n' ;;
  2) printf 'score: 12\n' ;;
  *) printf 'score: 11\n' ;;
esac
