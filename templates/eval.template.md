# Eval: {{NAME}}

Target: {{TARGET_FILES}}
Goal: {{GOAL}}

## Settings

- Method: {{METHOD}}
- Command: `{{COMMAND}}`
- Metric: {{METRIC}}, {{DIRECTION}}, best possible: {{LIMIT}}, target: {{TARGET_SCORE}}
- Min delta: {{MIN_DELTA}} (spread of 3 runs: {{SPREAD}})
- Judge criteria: {{JUDGE_CRITERIA}}
- Eval files: {{EVAL_FILES}}
- Answers: `eval/{{NAME}}/answers/`

`/autoresearch:improve` reads this block. Write "N/A" for a line that does not apply.

## Decisions

| # | Decision | Pick | Why |
|---|---|---|---|
| T0 | What counts as the grade | {{T0_PICK}} | {{T0_WHY}} |
| T1 | What the eval reads | {{T1_PICK}} | {{T1_WHY}} |
| T2 | Who grades | {{T2_PICK}} | {{T2_WHY}} |
| T3 | Where the cases come from | {{T3_PICK}} | {{T3_WHY}} |
| T4 | Known answers | {{T4_PICK}} | {{T4_WHY}} |
| T5 | Fair arms | {{T5_PICK}} | {{T5_WHY}} |
| T6 | Eval files the agent cannot reach | {{T6_PICK}} | {{T6_WHY}} |
| T7 | Runs and noise | {{T7_PICK}} | {{T7_WHY}} |
| T8 | Held-out cases | {{T8_PICK}} | {{T8_WHY}} |
| T9 | What the result cannot tell | {{T9_PICK}} | {{T9_WHY}} |

## Known-answer test

Run on {{DATE}} with Claude Code {{CLAUDE_VERSION}}: {{RIGHT}} of {{TOTAL}} right. Baseline: {{BASELINE}}.

| Answer | Expect | Actual | Right |
|---|---|---|---|
{{ANSWER_ROWS}}

## Limits

A result of this eval holds only for its cases, the date above, the model, and the graders. {{LIMITS}}
