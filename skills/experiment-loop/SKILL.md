---
name: experiment-loop
description: "Core iteration logic for autoresearch: propose a batch of candidates, let ar_loop evaluate them, keep only a gain that repeats, repeat."
---

# Experiment Loop

You think of changes. The script `ar_loop` does the rest: it applies each candidate, runs the eval, reruns the apparent winner, keeps or discards, writes the log and the dashboard, guards the eval, and decides when to stop. `/autoresearch:improve` already ran `ar_loop init`, so the baseline is set and a gain is possible.

Never edit a target file, an eval file, `program.md`, or `experiments.json` yourself. A candidate is a proposal, and only `ar_loop` puts it in place.

Your prompt gives the path of `loop.sh`. Source it in each Bash call, from the project root:

```bash
source "<path of loop.sh>" && ar_loop status
```

`ar_loop status` prints the goal, the target files, and the history. Run it first, and read the target files once.

## Follow "next"

Every `ar_loop` call prints one JSON object. Its `next` field is the next step:

| `next` | What you do |
|---|---|
| `propose` | Think of candidates, then `ar_loop run` |
| `continue` | `ar_loop continue`. The batch needs more time than one Bash call has |
| `judge` | Spawn the judges, then `ar_loop judged` |
| `stop` | Report the result |

Give each `run` and `continue` call a Bash `timeout` of 600000.

## Propose

Fill the batch: send `max_candidates` candidates in one call when you have that many separate ideas. One call for four ideas costs about the same as one call for one.

```bash
source "<path of loop.sh>" && ar_loop run <<'JSON'
[
  {"hypothesis": "Fewer words before the first command raise the score",
   "reasoning": "ASSUME: the reader stops at the long introduction",
   "diff_summary": "cut the introduction to one line",
   "edits": [{"path": "docs/guide.md", "old": "<text that occurs once>", "new": "<new text>"}]}
]
JSON
```

- An edit is `old` and `new`, or `content` with the whole new file. `old` must occur exactly once.
- Each candidate starts from the last kept version, not from the candidate before it.
- One hypothesis for each candidate, and a small change. Then a gain has one clear cause.
- Make the candidates of a batch different ideas that touch different text. Use `old` and `new`, with `old` as short as possible. When the minimum gain is 0, `ar_loop` merges all winners that still apply together, so one batch can keep several ideas.

Read `results` before the next batch:

- "Try it again on top of candidate N": the idea also won, but was not merged. Propose it again, adapted to the new kept version.
- "the gain did not repeat": it was noise. Do not propose it again.
- After a batch with no keep, change the approach. Do not tweak the same idea.
- After a keep, read the target again only if you need its new text.

## Judge

`judges` lists the judges that must vote. For each one, spawn an `autoresearch:judge` agent. Spawn all of them in one message, with `run_in_background: false`. A background judge reports to the main session, and the vote never arrives.

The whole prompt of a judge is `Judge task: <task>`, with its `task` path. The file holds the criteria and the two blind versions. Add nothing, because any other word can tell the judge which version is new.

Then send every vote in one call:

```bash
source "<path of loop.sh>" && ar_loop judged 1-1-1:A 1-1-2:tie
```

If a judge returns no valid verdict, spawn it once more. If it fails again, its verdict is `error`. If the Agent tool is missing or refuses to spawn, run `ar_loop stop error "Judges cannot spawn. Check CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH (needs 2 or more)."` Never judge a candidate yourself.

## Research

If you are out of ideas because you lack knowledge, use WebSearch, then `npx defuddle parse <url> --md`. Log what you learned. It does not count as a candidate:

```bash
source "<path of loop.sh>" && ar_loop research <<'JSON'
{"query": "<query>", "urls": ["<url>"], "learned": "<what you learned>"}
JSON
```

## Problems

- Exit 2 is bad input. The message names the fix.
- "differs from the last kept version": something edited a target outside the loop. Report it. Run `ar_loop restore` only if the edit is yours.
- If you must ask the user something, run `ar_loop stop paused "<question>"` first.
- `ar_loop` stops by itself when an eval file changes. Never record a new fingerprint to go on.

## Report

When `next` is `stop`, print this summary in the writing rules of `agents/experimenter.md`. Leave out a bucket that has nothing in it:

```
Done:
- Best <best score>, from baseline <baseline score>. Each kept gain repeated in a second run.
- <candidates> candidates: <kept> kept, <the rest> discarded. <eval_runs> eval runs.

Broken:
- <stop_reason, if status is paused or error>

Needs you:
- <a decision only the user can make, such as merging the kept change or raising max_iterations>

Next:
- <the next command to run, or "Nothing. The loop converged.">

Dashboard: file://<absolute path of .autoresearch/dashboard.html>
```
