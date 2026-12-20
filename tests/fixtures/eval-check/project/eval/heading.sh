#!/usr/bin/env bash
# A pass/fail eval: notes.md passes when it keeps its heading.
set -euo pipefail
if grep -qx '# Notes' notes.md; then
  printf '{"pass": true, "metric": 1, "reason": "heading found"}\n'
else
  printf '{"pass": false, "metric": 0, "reason": "heading missing"}\n'
fi
