# Changelog

## 3.1.0 — 2026-12-23

- **feat:** `/autoresearch:improve` does not start when no change could be kept: every metric already meets its target, or the best possible gain is not above `min_delta`. It asks for the best possible score of a shell metric. The loop also stops when a keep uses up the room to gain.
- **feat:** Metric targets now work. `experiments.json` stored an empty metric list, so no script could check a target.
- **feat:** A gain must repeat. The best candidate runs again next to the last kept version, and the second gain must also be above `min_delta`. For judges, a second pair must agree.
- **feat:** The loop evaluates up to 4 candidates in a batch, each from the last kept version. The defaults for a batch are 12 candidates in total and 8 in a row without a keep. An expensive eval uses a batch of 1 with the old limits, 10 and 3, or a `screen_command` that picks one candidate for the full eval.
- **feat:** With a repeatable eval (`min_delta` 0), the winners of a batch whose edits still apply together are merged and kept together.
- **feat:** The script writes the task file of each judge: the criteria and the two blind versions. The model passes only its path.
- **fix:** Two judges with swapped order replace three judges, and both must prefer the edit. With three, a judge that always picks A kept every edit, because the edit was A for two of them.
- **fix:** In a composite eval, the judges now count. They look at the winner of the shell metric, and drop it when both prefer the last kept version.
- **fix:** Two candidates of the same size no longer share a cached build, such as Python bytecode.
- **refactor:** `ar_loop` (`lib/loop.py`) does the fixed-rule work of the loop: baseline, size caps, evals, votes, keep or discard, log, dashboard, eval guard, and stop. The model only proposes candidates and spawns judges. It replaces `lib/eval.sh`, `lib/judge.sh`, `lib/snapshot.sh`, and `lib/experiment-log.sh`. A dashboard failure is a warning and no longer stops the loop.
- **test:** `tests/test_loop.sh` covers `ar_loop` and runs in CI.

## 3.0.1 — 2026-12-21

- **docs:** The `eval-design` skill says in T7 what a request to run the eval N times means: N consecutive runs on one frozen version of the target, and each run scores full marks. Any change to the target resets the count, a fresh subagent grades each run, and the report gives the score of each run.

## 3.0.0 — 2026-12-20

- **feat:** `/autoresearch:improve-agent` improves an agent or skill in two phases. It designs the eval with the new `eval-design` skill, then runs the improve loop with that eval.
- **feat:** The `eval-design` skill walks the eval decisions T0 to T9 and writes `eval/<name>/EVAL.md`. It measures the run-to-run noise of a shell eval and tests the eval with known answers before the loop trusts it.
- **feat:** `lib/eval-check.sh` adds `ar_eval_answers`, `ar_eval_noise`, `ar_eval_fingerprint`, and `ar_eval_guard`.
- **feat:** `/autoresearch:improve` asks which files make up the eval and refuses a target that is an eval file. If an eval file or `program.md` changes during the run, the loop stops with status `error`.
- **feat:** For a skill, agent, or plugin target, `/autoresearch:improve` points to `/autoresearch:improve-agent` in one line, then goes on.
- **refactor:** BREAKING: remove `/autoresearch:harness-check`, `/autoresearch:harness-build`, `/autoresearch:harness-improvement`, the `harness-probes` skill, `lib/probes.sh`, `lib/harness.sh`, `lib/build.sh`, and their templates and tests.

## 2.4.0 — 2026-12-08

- **feat:** The dashboard is a local HTML file that opens in the browser and reloads while the loop runs. The Artifact publish steps are removed.
- **feat:** `/autoresearch:harness-check` writes and opens `.autoresearch/harness.html`.
- **docs:** The experimenter writes its reasoning in simple English with FACT and ASSUME tags. The final summary uses Done, Broken, Needs you, and Next.

## 2.3.1 — 2026-10-03

- **fix:** libs now load when a command or skill sources them from zsh. They fall back to `$0` when `BASH_SOURCE` is unset, and functions use `AR_PLUGIN_DIR` and `AR_TEMPLATES_DIR` instead. Before this fix, sourcing from zsh outside the plugin failed with `BASH_SOURCE[0]: parameter not set`.

## 2.3.0 — 2026-10-03

- **feat:** LLM-judge evals use three blind `autoresearch:judge` agents. Each judge compares the last kept version with the edit, and a strict majority must prefer the edit to keep it. The experimenter no longer scores its own edit.
- **feat:** add `min_delta` to the experiment configuration. A shell-metric gain at or below it is discarded and counts toward the stopping limit. The default 0 keeps the old behavior.
- **feat:** `/autoresearch:improve` adds a default size cap of 150% of baseline for text targets. An edit over the cap is discarded without eval.
- **docs:** `/autoresearch:improve` offers `claude plugin eval` as the shell eval for skill and plugin targets.

## 2.2.3 — 2026-09-24

- **fix:** state the eval-metrics guard in `/autoresearch:improve` once, with its reason, instead of five times with rising emphasis.

## 2.2.2 — 2026-09-19

- **feat:** publish the live improvement dashboard as a private Claude Artifact. The dashboard now uses inline SVG and no external assets.

## 2.2.1 — 2026-09-19

- **fix:** rewrite prose across plugin files to clear the simple-english linter. No content or meaning changed, only sentence shape. "harness" stays: standard term for this plugin.

## 2.2.0 — 2026-08-10

- **feat:** keep/discard no longer requires git. The experiment loop now
  snapshots target files into `.autoresearch/snapshot/` instead of committing
  and checking out, so `/autoresearch:improve` runs against any directory,
  not just a git repo.
- **fix:** stops polluting real repos with per-iteration commits. Nothing read
  that history. The dashboard sources `reasoning` and `diff_summary` from
  `experiments.json`.
- **breaking:** iterations no longer record a commit SHA in `experiments.json`
  (iteration number already identifies them).
- **test:** `tests/test_snapshot.sh`: 12 assertions, including that a discard
  reverts to the last *kept* state rather than the baseline.

## 2.1.0 — 2026-08-04

- **refactor:** collapse experiment-loop Rules into steps
- **refactor:** source improve.md libs via ${CLAUDE_PLUGIN_ROOT}

## 2.0.0 — 2026-06-28

- **feat:** merge harness plugin into autoresearch (single plugin)

## 1.2.2 — 2026-06-27

- **feat:** glass + depth dashboard redesign

## 1.2.1 — 2026-06-27

- **feat:** redesign eval dashboard (Linear/Vercel-grade visuals + motion)

## 1.2.0 — 2026-06-07

- **refactor:** move harness commands and probes to standalone harness plugin
- **refactor:** convert harness-check and harness-improvement to deprecation shims

## 1.1.1 — 2026-06-06

- **fix:** infer metric direction, fix improvement %

## 1.0.0 — 2026-05-28

- **feat:** initial release of autoresearch plugin
