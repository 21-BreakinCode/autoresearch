---
description: "Improve an agent or skill: design its eval with the eval-design skill, test the eval with known answers, then run the improve loop"
allowed-tools: ["Read", "Write", "Edit", "Bash", "Glob", "Grep", "Agent", "AskUserQuestion", "WebSearch", "WebFetch"]
---

# /autoresearch:improve-agent

You improve an agent or skill in two phases. First you design its eval and test that eval. Then you run the improve loop with it. For a target that needs no eval design, the user runs `/autoresearch:improve` instead.

## Step 1: Design the eval

Read `${CLAUDE_PLUGIN_ROOT}/skills/eval-design/SKILL.md` and follow it for the goal and the target in the user's input. It writes `eval/<name>/EVAL.md` and tests the eval with known answers.

## Step 2: Gate on the known answers

Read the "Known-answer test" section of `eval/<name>/EVAL.md`.

- If an answer is wrong, do not start the loop. Show the table and say which answer the eval graded wrong. Ask the user to fix the case or the grader, then run the known answers again.
- If the eval is a shell eval and the known answers did not run, do not start the loop. Run them first, as the skill says under T4.
- If every answer is right, or the eval is a judge eval (T4 is "N/A"), go to Step 3.

## Step 3: Run the improve loop

Read `${CLAUDE_PLUGIN_ROOT}/commands/improve.md` and follow it from Step 1. These answers are already known, so improve does not ask for them again:

- the goal and the target files
- the eval method, the shell command, the metric with its direction, best possible score, and target, and the min delta, from the Settings block of `EVAL.md`
- the LLM judge criteria, from the same block
- the eval files, from the Settings block

improve asks only for what is still open, such as the stopping condition and the constraints. Add one line to the Constraints of `program.md`: `Eval design: eval/<name>/EVAL.md`.
