#!/usr/bin/env bash
# Checks of the eval itself, before and during the loop.
#
#   ar_eval_answers      known answers: is a known-bad version scored as bad?
#   ar_eval_noise        run-to-run spread of a metric, for min_delta
#   ar_eval_fingerprint  record the eval files at the start of a loop
#   ar_eval_guard        stop the loop when an eval file changed
#
# The checks are in eval_check.py. loop.py uses the same score parser and guard.

source "$(dirname "${BASH_SOURCE[0]:-$0}")/common.sh"

AR_EVAL_FINGERPRINT_FILE="${AR_AUTORESEARCH_DIR}/eval-fingerprint.txt"

# ar_eval_answers <answers dir> <eval command> [metric] [direction]
# Each sub-folder of <answers dir> is one known answer. It mirrors the project
# paths of the files it replaces, and its expect file holds pass, fail,
# better, or worse. better and worse compare <metric> with a baseline run on
# the current files. direction is higher_is_better (default) or
# lower_is_better. Every replaced file is restored, also on an error, Ctrl-C,
# SIGTERM, or SIGHUP.
# Prints one JSON object. Exit: 0 every answer right, 1 a wrong answer,
# 2 bad input, 130 stopped by a signal (files restored).
ar_eval_answers() {
  _ar_eval_check_py answers "$@"
}

# ar_eval_noise <eval command> <metric> [runs]
# Runs the eval on the unchanged target <runs> times (default 3) and prints
# the values and their spread (largest minus smallest).
# Exit: 0 done, 2 a run printed no score.
ar_eval_noise() {
  _ar_eval_check_py noise "$@"
}

# ar_eval_fingerprint <file>...
# Writes the SHA-256 of each eval file to .autoresearch/eval-fingerprint.txt.
# Exit: 0 written, 2 no file given or a file is missing.
ar_eval_fingerprint() {
  ar_ensure_dir
  _ar_eval_check_py fingerprint "${AR_EVAL_FINGERPRINT_FILE}" "$@"
}

# ar_eval_guard
# Compares each eval file with .autoresearch/eval-fingerprint.txt and prints
# one "changed: <path>" line for each file that changed or is gone.
# Exit: 0 unchanged, 1 a file changed, 2 no fingerprint.
ar_eval_guard() {
  _ar_eval_check_py guard "${AR_EVAL_FINGERPRINT_FILE}"
}

_ar_eval_check_py() {
  python3 "${AR_PLUGIN_DIR}/lib/eval_check.py" "$@"
}
