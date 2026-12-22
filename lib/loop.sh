#!/usr/bin/env bash
# ar_loop: the fixed-rule work of the improve loop. See loop.py for the commands.

source "$(dirname "${BASH_SOURCE[0]:-$0}")/common.sh"

# ar_loop <init|run|continue|judged|research|stop|restore|status> [argument]...
# Exit: 0 go on or complete, 1 stopped on a problem, 2 bad input,
# 3 no headroom (init only), 130 stopped by a signal (targets restored).
ar_loop() {
  python3 "${AR_PLUGIN_DIR}/lib/loop.py" "$@"
}
