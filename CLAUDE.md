# autoresearch

Claude Code plugin for an edit-eval-keep/discard loop on any artifact. For an agent or skill, it designs and tests the eval before the loop trusts it. Inspired by karpathy/autoresearch.

## Standards

- Shell scripts follow POSIX conventions with `set -euo pipefail`
- All bash functions prefixed with `ar_`

## Project Structure

- `commands/`
  - `/autoresearch:improve`: run the iteration loop on a user-supplied goal
  - `/autoresearch:improve-agent`: design and test the eval of an agent or skill with the `eval-design` skill, then run the improve loop
- `agents/`: `experimenter` subagent (proposes candidates and follows `ar_loop`), `judge` subagent (blind paired verdicts for LLM-judge evals, spawned by the experimenter)
- `skills/`
  - `experiment-loop`: how to propose candidates and follow the `next` field of `ar_loop`
  - `eval-design`: the eval decisions T0 to T9, `EVAL.md`, noise runs, and known answers
- `lib/`: `loop.sh`, `loop.py`, and `loop_config.py` (`ar_loop`: headroom gate, batches, evals, votes, keep or discard, log, stop), `eval-check.sh` and `eval_check.py` (known answers, noise, eval guard, score parser), `dashboard.sh`, `common.sh`
  - The model proposes and judges vote. Every fixed rule of the loop belongs in `loop.py`, never in a prompt
- `templates/`: HTML dashboard template, program.md template, EVAL.md template
- `tests/`: `run-tests.sh` (runs in CI) with fixtures under `tests/fixtures/`, and `test_loop.sh` (runs in CI)

Commands source libs via `${CLAUDE_PLUGIN_ROOT}/lib/…`. Libs source siblings via `$(dirname "${BASH_SOURCE[0]:-$0}")/…` so they also load from zsh. Functions use `AR_PLUGIN_DIR` / `AR_TEMPLATES_DIR`, because zsh sets `$0` to the function name inside a function.

## Runtime Artifacts

Created in the user's project directory under `.autoresearch/`:
- `program.md`: generated experiment spec
- `experiments.json`: structured log of every candidate
- `batch.json`, `candidates/`, `snapshot/`, `judge/`: the open batch, its files, the last kept version, and the blind copies
- `dashboard.html`: local run dashboard. It opens in the browser and reloads every 10 s while the loop runs
- `eval-fingerprint.txt`: SHA-256 sums of the eval files and `program.md`, which the loop compares after each eval

The `eval-design` skill also writes into the user's project, so the files stay in git:
- `eval/<name>/EVAL.md`: eval settings, the T0 to T9 decisions, the known-answer result, and the limits
- `eval/<name>/answers/<kind>-<label>/`: known answers, each with an `expect` file
