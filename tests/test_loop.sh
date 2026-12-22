#!/usr/bin/env bash
# Tests for ar_loop (lib/loop.py): headroom gate, batches, confirmation, judges, stops, recovery.
set -euo pipefail

LIB_DIR="$(cd "$(dirname "$0")/.." && pwd)/lib"
# shellcheck disable=SC1091
source "${LIB_DIR}/loop.sh"
# A version-manager shim can take a second for each start. The tests start Python about 100 times.
PATH="$(dirname "$(python3 -c 'import sys; print(sys.executable)')"):${PATH}"

check() {  # <description> <expected> <actual>
  if [ "$2" = "$3" ]; then echo "  PASS  $1"
  else echo "  FAIL  $1 (expected '$2', got '$3')"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# A project whose eval prints the number in t.txt. eval.sh logs each run in runs.log.
new_project() {
  mkdir -p "${WORK}/$1" && cd "${WORK}/$1"
  echo 10 > t.txt
  printf 'echo "score: $(cat t.txt)"\necho run >> runs.log\n' > eval.sh
}
CONFIG='{"goal":"g","method":"shell","command":"bash eval.sh","targets":["t.txt"],"eval_files":["eval.sh"],"batch_size":4,
  "metrics":[{"name":"score","direction":"higher_is_better"}]}'
JUDGE_CONFIG='{"goal":"g","method":"judge","criteria":"clear","targets":["t.txt"],"eval_files":["eval.sh"],"batch_size":4}'

# start <jq filter on the config> [config]: runs init. Sets OUT and CODE.
start() { call init <<< "$(jq -c "$1" <<< "${2:-${CONFIG}}")"; }
call() { CODE=0; OUT="$(ar_loop "$@" 2>err.log)" || CODE=$?; }
# batch <value>...: one candidate for each value of t.txt
batch() { call run <<< "$(printf '%s\n' "$@" | jq -Rnc '[inputs | {hypothesis: ("write " + .), edits: [{path: "t.txt", content: (. + "\n")}]}]')"; }
out() { jq -r "$1" <<< "${OUT}"; }
statuses() { jq -r '[.iterations[] | select(.type == "experiment") | .status] | join(" ")' .autoresearch/experiments.json; }

test_headroom_gate() {
  echo "Test: headroom gate"
  new_project gate-limit; echo 100 > t.txt
  start '.min_delta=4.3 | .metrics[0].limit=100'
  check "a full-mark baseline does not start" "3 stop" "${CODE} $(out .next)"
  check "the reason names the best possible gain" "true" "$(out '.stop_reason | contains("best possible gain in score is 0")')"
  batch 120
  check "a run after a refused start is refused" 2 "${CODE}"
  new_project gate-delta; echo 96 > t.txt
  start '.min_delta=4 | .metrics[0].limit=100'
  check "a best gain equal to min_delta does not start" 3 "${CODE}"
  start '.min_delta=3 | .metrics[0].limit=100'
  check "a best gain above min_delta starts" "0 propose" "${CODE} $(out .next)"
  new_project gate-target
  start '.metrics[0].target=10'
  check "a met target does not start" 3 "${CODE}"
  start '.metrics[0].target=11'
  check "an unmet target starts" 0 "${CODE}"
  new_project gate-lower; echo 0 > t.txt
  start '.metrics[0].direction="lower_is_better" | .metrics[0].limit=0'
  check "a lower-is-better metric at its limit does not start" 3 "${CODE}"
}

test_init_rejects_bad_input() {
  echo "Test: init rejects bad input"
  new_project bad-input
  start .; check "a batch of 4 has the limits 12 and 8" "12 8" "$(jq -r '.config | "\(.max_iterations) \(.consecutive_non_improvements_limit)"' .autoresearch/experiments.json)"
  start 'del(.batch_size)'; check "the default is one candidate with the limits 10 and 5" "1 10 5" "$(jq -r '.config | "\(.batch_size) \(.max_iterations) \(.consecutive_non_improvements_limit)"' .autoresearch/experiments.json)"
  start '.targets=["eval.sh"]'; check "a target that is an eval file" 2 "${CODE}"
  start '.targets=["../x"]'; check "a target outside the project" 2 "${CODE}"
  start '.targets=["none.txt"]'; check "a missing target" 2 "${CODE}"
  start '.metrics[0].direction="up"'; check "an unknown direction" 2 "${CODE}"
  start '.min_delta="x"'; check "a min_delta that is not a number" 2 "${CODE}"
  start '.batch_size=0'; check "a batch size of 0" 2 "${CODE}"
  start '.command="echo none"'; check "a baseline without a score" 2 "${CODE}"
}

test_a_batch_of_four() {
  echo "Test: a batch of four"
  new_project batch; start .
  batch 9 12 15 10
  check "only the best candidate is kept" "discarded discarded kept discarded" "$(statuses)"
  check "the target holds the kept version" 15 "$(cat t.txt)"
  check "the best score moved" 15 "$(out .best.score)"
  check "a second winner is offered again" "true" "$(out '.results[1].note | contains("Try it again on top of candidate 3")')"
  check "a no-op is not evaluated" "true" "$(out '.results[3].note | contains("it changes nothing")')"
  check "baseline, 3 candidates, and 2 reruns are 6 eval runs" 6 "$(wc -l < runs.log | tr -d ' ')"
  batch 1 2 3 4 5
  check "more candidates than the batch size are refused" 2 "${CODE}"
  check "the dashboard shows the batch" 1 "$(grep -c '"hypothesis": "write 15"' .autoresearch/dashboard.html)"
}

test_edits() {
  echo "Test: edits"
  new_project edits; printf 'a b a\n10\n' > t.txt; printf 'echo "score: $(tail -1 t.txt)"\n' > eval.sh; start '.size_caps={"t.txt":20}'
  call run <<< '[{"hypothesis":"once","edits":[{"path":"t.txt","old":"b","new":"c"},{"path":"t.txt","old":"10","new":"20"}]},
  {"hypothesis":"twice","edits":[{"path":"t.txt","old":"a","new":"x"}]},
  {"hypothesis":"other file","edits":[{"path":"eval.sh","content":"echo score: 99"}]},
  {"hypothesis":"too big","edits":[{"path":"t.txt","old":"b","new":"bbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}]'
  check "an old/new edit is applied" "a c a 20" "$(tr '\n' ' ' < t.txt | sed 's/ $//')"
  check "old text that occurs twice is refused" "true" "$(out '.results[1].note | contains("occurs 2 times")')"
  check "a candidate cannot edit an eval file" "true" "$(out '.results[2].note | contains("not a target file")')"
  check "a candidate over the size cap is refused" "true" "$(out '.results[3].note | contains("over size cap")')"
}

test_no_stale_cache() {
  echo "Test: no stale cache"
  new_project cache; echo 'n = 10' > t.py
  printf 'python3 -c "import t; print(t.n)" | sed "s/^/score: /"\n' > eval.sh
  start '.targets=["t.py"]'
  call run <<< '[{"hypothesis":"a","edits":[{"path":"t.py","old":"10","new":"11"}]},{"hypothesis":"b","edits":[{"path":"t.py","old":"10","new":"12"}]},{"hypothesis":"c","edits":[{"path":"t.py","old":"10","new":"13"}]}]'
  check "each candidate of the same size gets its own score" "discarded discarded kept 13" "$(statuses) $(out .best.score)"
}

test_a_win_must_repeat() {
  echo "Test: a win must repeat"
  new_project lucky
  # The third eval run (the candidate) is lucky, every other run prints 10.
  printf 'echo run >> runs.log\n[ "$(wc -l < runs.log)" -eq 2 ] && echo "score: 50" || echo "score: 10"\n' > eval.sh
  start .; batch 11
  check "a lucky score is not kept" "discarded" "$(statuses)"
  check "the note says that the gain did not repeat" "true" "$(out '.results[0].note | contains("did not repeat")')"
  check "the target is back" 10 "$(cat t.txt)"
  new_project lucky-baseline
  # The first run of the kept version prints 0, every later run prints the number in t.txt.
  printf 'echo run >> runs.log\n[ "$(wc -l < runs.log)" -eq 1 ] && echo "score: 0" || echo "score: $(cat t.txt)"\n' > eval.sh
  start .; batch 9
  check "a failed rerun corrects an unlucky baseline" "discarded 5" "$(statuses) $(out .best.score)"
  new_project noisy; start '.min_delta=2'
  batch 12; check "a gain equal to min_delta is discarded" "discarded" "$(statuses)"
  batch 13; check "a gain above min_delta is kept" "discarded kept" "$(statuses)"
}

test_stops() {
  echo "Test: stops"
  new_project stop-target; start '.metrics[0].target=20'; batch 25
  check "a target that is met stops the loop" "stop every metric meets its target" "$(out '.next + " " + .stop_reason')"
  new_project stop-limit; start '.metrics[0].limit=12 | .min_delta=1'; batch 12
  check "no headroom after a keep stops the loop" "stop complete" "$(out '.next + " " + .status')"
  new_project stop-discards; start '.batch_size=2 | .consecutive_non_improvements_limit=4'
  batch 1 2; check "2 discards go on" propose "$(out .next)"
  batch 3 4; check "4 discards stop" stop "$(out .next)"
  new_project stop-max; start '.max_iterations=5'
  batch 11 1 1 1; check "the last batch is clipped to the cap" 1 "$(out .max_candidates)"
  batch 12; check "max_iterations stops" stop "$(out .next)"
  new_project stop-errors; printf 'n=$(cat t.txt); [ "$n" -lt 50 ] && echo "score: $n"\n' > eval.sh; start .
  batch 60 61
  check "a batch of only eval errors pauses" "1 stop paused" "${CODE} $(out '.next + " " + .status')"
  check "the target is back after an eval error" 10 "$(cat t.txt)"
}

test_eval_guard() {
  echo "Test: eval guard"
  new_project guard; printf 'grep -q 11 t.txt && echo "# x" >> eval.sh\necho "score: $(cat t.txt)"\n' > eval.sh; start .; batch 11
  check "a changed eval file stops with an error" "1 stop error" "${CODE} $(out '.next + " " + .status')"
  check "the target is back after a changed eval" 10 "$(cat t.txt)"
  echo 20 > t.txt; echo 'echo "score: $(cat t.txt)"' > eval.sh; start .
  check "a new start after a stop keeps the later work" "0 20" "${CODE} $(cat t.txt)"
}

test_screen() {
  echo "Test: screen"
  new_project screen; start '.screen_command="bash eval.sh; echo s >> screens.log"'; batch 11 14 12
  check "only the best screened candidate gets the full eval" "discarded kept discarded" "$(statuses)"
  check "three screens ran" 3 "$(wc -l < screens.log | tr -d ' ')"
  check "baseline, 3 screens, 1 eval, 2 reruns" 7 "$(wc -l < runs.log | tr -d ' ')"
}

test_call_time_and_recovery() {
  echo "Test: call time and recovery"
  new_project slow; start .
  AR_LOOP_CALL_SECONDS=0 batch 11 12
  check "a batch hands back when the call time is over" continue "$(out .next)"
  check "the kept version is in place between calls" 10 "$(cat t.txt)"
  batch 13; check "a second batch is refused while one is open" 2 "${CODE}"
  for _ in 1 2 3 4 5; do AR_LOOP_CALL_SECONDS=0 call continue; [ "$(out .next)" = continue ] || break; done
  check "continue finishes the batch" "discarded kept" "$(statuses)"
  new_project killed; printf 'grep -q 11 t.txt && [ ! -f go ] && { touch waiting; sleep 20; }\necho "score: $(cat t.txt)"\n' > eval.sh; start .
  printf '[{"hypothesis":"h","edits":[{"path":"t.txt","content":"11\\n"}]}]' > batch-input.json
  python3 "${LIB_DIR}/loop.py" run < batch-input.json > killed.json 2>/dev/null &
  KILLED_PID=$!
  for _ in $(seq 100); do [ -f waiting ] && break; sleep 0.1; done
  kill -TERM "${KILLED_PID}"; wait "${KILLED_PID}" && KILLED_CODE=0 || KILLED_CODE=$?
  check "SIGTERM restores the target" "130 10" "${KILLED_CODE} $(cat t.txt)"
  touch go; call continue
  check "continue goes on after a kill" kept "$(statuses)"
  new_project killed-hard; printf 'grep -q 11 t.txt && { touch waiting; sleep 20; }\necho "score: $(cat t.txt)"\n' > eval.sh; start .
  python3 "${LIB_DIR}/loop.py" run < ../killed/batch-input.json > killed.json 2>/dev/null &
  KILLED_PID=$!
  for _ in $(seq 100); do [ -f waiting ] && break; sleep 0.1; done
  kill -KILL "${KILLED_PID}"; wait "${KILLED_PID}" 2>/dev/null || true
  call stop paused "asks the user"; start .
  check "init after SIGKILL does not drop the only copy of the kept version" "2 11 10" "${CODE} $(cat t.txt .autoresearch/snapshot/t.txt | tr '\n' ' ' | sed 's/ $//')"
  call restore; echo 20 > t.txt; start .
  check "init after a restore keeps later work" "0 20" "${CODE} $(cat t.txt)"
  new_project call-time; printf 'sleep 1\necho "score: $(cat t.txt)"\n' > eval.sh; start .
  AR_LOOP_CALL_SECONDS=0 batch 11
  check "one call never starts the rerun after its time is over" "continue 2" "$(out '.next + " " + (.eval_runs | tostring)')"
  cd ../killed
  echo user > t.txt; batch 12
  check "an edit from outside the loop is not overwritten" "2 user" "${CODE} $(cat t.txt)"
  call restore; check "restore brings the kept version back" 11 "$(cat t.txt)"
}

test_two_blind_judges() {
  echo "Test: two blind judges"
  new_project judges; start . "${JUDGE_CONFIG}"; batch 11 12
  check "two judges for each candidate" "1-1-1 1-1-2 2-1-1 2-1-2" "$(out '[.judges[].judge] | join(" ")')"
  check "the first judge sees the edit as A" "11 10" "$(cat .autoresearch/judge/1-1-1/A/t.txt .autoresearch/judge/1-1-1/B/t.txt | tr '\n' ' ' | sed 's/ $//')"
  check "the task file holds the criteria and no hint" "clear 0" "$(sed -n 5p .autoresearch/judge/1-1-1/task.md) $(grep -ciE 'edit|new|kept' .autoresearch/judge/1-1-1/task.md || true)"
  check "the second judge sees the edit as B" "10 11" "$(cat .autoresearch/judge/1-1-2/A/t.txt .autoresearch/judge/1-1-2/B/t.txt | tr '\n' ' ' | sed 's/ $//')"
  call judged 1-1-1:A; check "a missing verdict is refused" 2 "${CODE}"
  call judged 1-1-1:A 1-1-2:A 2-1-1:A 2-1-2:A
  check "judges that always say A keep nothing" "discarded discarded" "$(statuses)"
  batch 13 14; call judged 3-1-1:A 3-1-2:B 4-1-1:A 4-1-2:B
  check "a winner gets a second pair of judges" "3-2-1 3-2-2" "$(out '[.judges[].judge] | join(" ")')"
  call judged 3-2-1:A 3-2-2:tie
  check "one more vote and a tie confirm the win" "discarded discarded kept discarded" "$(statuses)"
  check "the target holds the judged winner" 13 "$(cat t.txt)"
  batch 15; call judged 5-1-1:A 5-1-2:B; call judged 5-2-1:A 5-2-2:A
  check "a vote for the kept version blocks the keep" 13 "$(cat t.txt)"
  batch 17; echo user > t.txt; call judged 6-1-1:A 6-1-2:B
  check "an edit made while judges work is not overwritten" "2 user" "${CODE} $(cat t.txt)"
  call restore; call judged 6-1-1:tie 6-1-2:tie
  batch 16; call judged 7-1-1:error 7-1-2:B
  check "a judge error is a discard" "true" "$(out '.results[0].note | contains("a judge gave no verdict")')"
}

test_composite() {
  echo "Test: composite"
  new_project composite; start '.method="composite" | .criteria="clear"'; batch 11 9
  check "judges see only the shell winner" "1-1-1 1-1-2" "$(out '[.judges[].judge] | join(" ")')"
  call judged 1-1-1:B 1-1-2:A
  check "two votes for the kept version veto the winner" "discarded discarded 10" "$(statuses) $(cat t.txt)"
  batch 12; call judged 3-1-1:tie 3-1-2:tie
  check "ties keep the shell winner" 12 "$(cat t.txt)"
}

test_log_commands() {
  echo "Test: log commands"
  new_project log; start .
  call research <<< '{"query":"q","urls":["u"],"learned":"l"}'
  check "research is not a candidate" "0 research" "$(out .candidates) $(jq -r '.iterations[0].type' .autoresearch/experiments.json)"
  call stop paused "asks the user"; check "stop marks the status" "paused asks the user" "$(jq -r '.status + " " + .stop_reason' .autoresearch/experiments.json)"
  call status; check "status prints the history" q "$(out '.history[0].query')"
  new_project no-dashboard; start .; rm -rf .autoresearch/dashboard.html; mkdir .autoresearch/dashboard.html; batch 11
  check "a dashboard failure does not stop the loop" "0 kept" "${CODE} $(statuses)"
  check "the failure is a warning" 1 "$(grep -c 'dashboard was not updated' err.log)"
}

GROUPS_IN_PARALLEL=4
TEST_GROUPS=(
  test_headroom_gate
  test_init_rejects_bad_input
  test_a_batch_of_four
  test_edits
  test_no_stale_cache
  test_a_win_must_repeat
  test_stops
  test_eval_guard
  test_screen
  test_call_time_and_recovery
  test_two_blind_judges
  test_composite
  test_log_commands
)

# Each group has its own projects, so groups run side by side. A group that ends early is a failure.
running=0
for group in "${TEST_GROUPS[@]}"; do
  ( "${group}" > "${WORK}/${group}.out" 2>&1 || echo "  FAIL  ${group} ended early with code $?" >> "${WORK}/${group}.out" ) &
  running=$((running + 1))
  if [ "${running}" -eq "${GROUPS_IN_PARALLEL}" ]; then wait; running=0; fi
done
wait
for group in "${TEST_GROUPS[@]}"; do cat "${WORK}/${group}.out"; done > "${WORK}/all.out"
cat "${WORK}/all.out"
PASS="$(grep -c '^  PASS' "${WORK}/all.out" || true)"
FAIL="$(grep -c '^  FAIL' "${WORK}/all.out" || true)"

printf '\n  %s passed, %s failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
