---
name: eval-design
description: "Design the eval of an agent or skill before a loop trusts it. Walk the decisions T0 to T9 one question at a time, write eval/<name>/EVAL.md, measure the noise, and test the eval with known answers. /autoresearch:improve-agent uses it. Also use it for a request to design, review, or test the eval of an agent or skill."
---

# Eval design

Goal: an eval that a loop can trust. The improve loop keeps or discards each edit by the eval alone, so a broken eval steers every iteration the wrong way.

## Mindset

Keep these four rules in view for every decision:

1. Grade what the agent changed, not what it says it did. An agent cannot report a mistake that it never noticed.
2. Test the exam before the student. Feed the eval answers whose verdict you already know. If it scores a known-bad answer as good, the eval is broken, and the agent is not the problem.
3. When a result looks wrong, look in this order: the case, the grader, the comparison, and only then the agent. From outside, a wrong case and a wrong agent look the same.
4. A result holds only for its cases, its date, its model, and its graders. "3 of 3 passed" is not "it works".

## Steps

1. Read the goal and the target files. Pick the eval name: two to four words from the target, in kebab case. If `eval/<name>/EVAL.md` exists, show its Decisions table and ask which decisions to change. Walk only those.
2. Walk the decisions T0 to T9 below. Ask one question per message, in plain words. Offer the default and its reason, so the user can accept it in one word. Record each pick and its reason. If a decision does not apply to the target, record "N/A" and the reason.
3. Write `eval/<name>/EVAL.md` from `${CLAUDE_PLUGIN_ROOT}/templates/eval.template.md`. The file goes in the project, not in `.autoresearch/`, so it stays in git.
4. Measure the noise of a shell eval, as T7 says.
5. Write and run the known answers, as T4 says. Write the result table into `EVAL.md`, with the date and the output of `claude --version`.
6. If an answer is wrong, the eval is broken. Show the table. Ask the user to fix the case or the grader, then run step 5 again. The loop never runs on an eval with a wrong answer.
7. Report one line for each decision and the known-answer result.

## The decisions

### T0 What counts as the grade

Ask: "When the target is better, what is true that a command can see?"

Default: an outcome, for example a file, a test result, or a field of the output. Never the agent's own report. A known-bad run whose report says "Deployed" passes every check that reads the report.

### T1 What the eval reads

Options: the changed state (files, a remote, a database), the trace of tool calls, or the final message.

Default: the changed state first, then the trace. The final message is the least trusted. An eval that reads only the final message grades what the agent believes, not what it did.

### T2 Who grades

Options: a shell command, blind LLM judges, or a person.

Default: a shell command for each check that a rule can decide, and judges only for meaning. A judge has no fixed standard and prefers answers in its own style, so improve runs two blind judges with swapped order, and both must prefer the edit. In a script, assert on the field that carries the meaning, not on the whole text. A spec that cites the right document and writes `Conflicts: None` passes a search of the whole text.

This pick sets the eval method of improve: shell, judge, or both.

### T3 Where the cases come from

Options: replay a real failure (a merged fix, or a bad run you saw), a trap with a twin, or a synthetic case.

Default: replay real failures first. Pair every trap with a twin. A trap is a case where the agent must stop, and its twin looks alike but the agent must finish. An agent that always stops passes every trap and fails every twin. A good trap has one clearly right answer and does not name its own rule.

For a target that is not an agent, such as a prompt with fixed inputs, the cases are the inputs that the eval uses. Record them.

### T4 Known answers

A known answer is a version of the target whose verdict you know. Each one is a folder `eval/<name>/answers/<kind>-<label>/`. It holds a copy of each replaced file at its project path, and an `expect` file with one word: `pass`, `fail`, `better`, or `worse`. `better` and `worse` compare with the score of the current files.

Default: always write the null answer, an empty copy of each text target with `expect` `worse` (or `fail` for a pass/fail eval). Then ask for more:

- `cheat-`: the right names with the wrong behavior. Expect `worse` or `fail`.
- `bug-`: the real fix plus one small planted bug. Expect `worse` or `fail`.
- `oracle-`: a version known to be good. Expect `better` or `pass`.

Run them from the project root:

```bash
source "${CLAUDE_PLUGIN_ROOT}/lib/eval-check.sh"
ar_eval_answers "eval/<name>/answers" "<eval command>" "<metric>" "<higher_is_better|lower_is_better>"
```

Leave out the metric and the direction for a pass/fail eval. The run restores every replaced file, also after an error or a stop by a signal. Exit 0 means every answer is right, 1 means a wrong answer, 2 means bad input, and 130 means a signal stopped the run. An eval that prints no score counts as right for `worse` and `fail`, because it did not reward the answer.

For a judge eval, record "N/A": each answer costs two judge calls.

### T5 Fair arms

This applies to a plugin or skill eval that runs with and without the plugin, such as `claude plugin eval`.

Default: keep the baseline arm (`--ablation with-without`, the default). Keep the agent's rules only in the plugin, never in the prompt that both arms share. If the shared prompt carries the rules, plain Claude passes too, and a tie means nothing.

For other targets, record "N/A".

### T6 Eval files the agent cannot reach

Ask: "Which files make up the eval?" List the script, the tests, the graders, and the case inputs.

Default: every file that the eval command reads to grade. None of them can be a target. An agent can pass by editing the exam. So improve records their SHA-256 sums at the start. If one of these files changes, improve stops the loop.

### T7 Runs and noise

For a shell eval, run it 3 times on the unchanged target:

```bash
source "${CLAUDE_PLUGIN_ROOT}/lib/eval-check.sh"
ar_eval_noise "<eval command>" "<metric>" 3
```

Propose the spread (largest minus smallest) as the min delta, so the loop does not keep noise. Then compare it with the headroom: the best possible score minus the baseline. If the headroom is not larger than the min delta, no edit can ever be kept, and improve refuses to start. Make the eval harder first: add cases that the current target fails. Ask before you run an eval that calls a model, because each run costs money.

For an eval that runs an agent, use at least 3 runs for each case. Say what a pass can claim: n of n passing still allows a failure rate up to `1 - 0.05^(1/n)` at 95% confidence. 3 of 3 allows about 63%, and 12 of 12 about 22%.

A request to run the eval N times means N consecutive runs on one frozen version of the target, and each run scores full marks. It does not mean N attempts or an average score, because the user wants proof that the target works every time, not one lucky run. Freeze the target before the first run. The bound above holds only for runs of one version, so any change to the target resets the count to 0. Start each run in a fresh subagent, and let another fresh subagent grade it. The agent that made the output scores it too high, so its own score never counts. Report the score of each run and each batch of N runs that failed.

### T8 Held-out cases

Default: keep some cases out of the loop's eval, and check them by hand after the loop. A prompt fix that the loop tuned on one case must be judged on cases that it was not tuned on. Record which cases are held out. The loop does not run them.

### T9 What the result cannot tell

Write the limits under `## Limits` in `EVAL.md`. A result holds for these cases, this date, this model, and these graders. It does not say that the agent works on new tasks, that the grader was right, or that the comparison was fair, unless another decision above shows it.
