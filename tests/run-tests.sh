#!/usr/bin/env bash
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="${PLUGIN_DIR}/templates/dashboard.html"
DASHBOARD_LIB="${PLUGIN_DIR}/lib/dashboard.sh"
IMPROVE_COMMAND="${PLUGIN_DIR}/commands/improve.md"
EXPERIMENT_LOOP_SKILL="${PLUGIN_DIR}/skills/experiment-loop/SKILL.md"
EXPERIMENTER_AGENT="${PLUGIN_DIR}/agents/experimenter.md"

PASS=0
FAIL=0

assert() {
  local description="$1"
  shift

  if "$@"; then
    printf '  PASS  %s\n' "${description}"
    PASS=$((PASS + 1))
  else
    printf '  FAIL  %s\n' "${description}"
    FAIL=$((FAIL + 1))
  fi
}

assert_contains() {
  local file_path="$1"
  local expected_text="$2"
  grep -Fq -- "${expected_text}" "${file_path}"
}

assert_not_contains() {
  local file_path="$1"
  local unexpected_text="$2"
  ! grep -Fq -- "${unexpected_text}" "${file_path}"
}

assert_fails() {
  ! "$@" 2>/dev/null
}

assert_frontmatter_tool() {
  local file_path="$1"
  local field_name="$2"
  local tool_name="$3"
  grep -m 1 "^${field_name}:" "${file_path}" | grep -Fq "\"${tool_name}\""
}

printf 'Test: dashboard page template\n'
assert "keeps the required title" assert_contains "${TEMPLATE}" "<title>Autoresearch Dashboard</title>"
assert "uses an inline SVG chart" assert_contains "${TEMPLATE}" '<svg id="scoreChart" viewBox="0 0 720 220" role="img" aria-label="Score over iterations"></svg>'
assert "sizes the SVG chart to its container" assert_contains "${TEMPLATE}" '#scoreChart { display: block; width: 100%; height: auto; }'
assert "wraps the iteration table for horizontal scrolling" assert_contains "${TEMPLATE}" '<div class="table-container">'
assert "constrains iteration table overflow" assert_contains "${TEMPLATE}" '.table-container { max-width: 100%; overflow-x: auto; }'
assert "renders the SVG chart" assert_contains "${TEMPLATE}" 'function renderScoreChart()'
assert "shows the no-score message with visible text" assert_contains "${TEMPLATE}" 'fill="currentColor">No score data</text>'
assert "keeps gaps between missing score points" assert_contains "${TEMPLATE}" 'index === 0 || !points[index - 1]'
assert "has no remote assets" bash -c '! grep -Eq "https?://|//cdn\." "$1"' _ "${TEMPLATE}"
assert "has no Chart.js renderer" assert_not_contains "${TEMPLATE}" 'new Chart('
assert "is a full HTML document" assert_contains "${TEMPLATE}" '<!DOCTYPE html>'
assert "reloads only while running" assert_contains "${TEMPLATE}" "if (DATA.status === 'running') setTimeout(() => location.reload(), 10000);"
assert "has a needs-you block" assert_contains "${TEMPLATE}" 'id="needsYou"'
assert "has a page open helper" assert_contains "${DASHBOARD_LIB}" 'ar_page_open()'

printf 'Test: local page lifecycle instructions\n'
assert_no_frontmatter_tool() {
  ! assert_frontmatter_tool "$@"
}
assert "improve does not allow Artifact" assert_no_frontmatter_tool "${IMPROVE_COMMAND}" "allowed-tools" "Artifact"
assert "experimenter does not use Artifact" assert_no_frontmatter_tool "${EXPERIMENTER_AGENT}" "tools" "Artifact"
for instruction_file in "${IMPROVE_COMMAND}" "${EXPERIMENT_LOOP_SKILL}" "${EXPERIMENTER_AGENT}"; do
  assert "$(basename "${instruction_file}") never names Artifact" assert_not_contains "${instruction_file}" 'Artifact'
  assert "$(basename "${instruction_file}") has no dashboard URL" assert_not_contains "${instruction_file}" '<dashboard_url>'
done
assert "improve opens the dashboard" assert_contains "${IMPROVE_COMMAND}" 'ar_page_open "${AR_DASHBOARD_FILE}"'
assert "loop reports the local dashboard" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'Dashboard: file://'
assert "experimenter has writing rules" assert_contains "${EXPERIMENTER_AGENT}" '## Writing rules'
assert "experimenter tags facts" assert_contains "${EXPERIMENTER_AGENT}" 'FACT:'
assert "experimenter tags guesses" assert_contains "${EXPERIMENTER_AGENT}" 'ASSUME:'
assert "loop marks a stop when judges cannot spawn" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'ar_loop stop error'
assert "loop marks a stop that waits for the user" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'ar_loop stop paused'
assert "shows a dash for a candidate with no score" assert_contains "${TEMPLATE}" "\${score ?? '—'}"
assert "needs-you text points to the chat" assert_contains "${TEMPLATE}" 'The chat has the reason.'
assert "expanded rows survive the reload" assert_contains "${TEMPLATE}" "sessionStorage.setItem('openRows'"
for summary_label in 'Done:' 'Broken:' 'Needs you:' 'Next:'; do
  assert "loop summary has ${summary_label}" assert_contains "${EXPERIMENT_LOOP_SKILL}" "${summary_label}"
done
assert "experimenter can spawn judges" assert_frontmatter_tool "${EXPERIMENTER_AGENT}" "tools" "Agent"
assert "loop runs judges in the foreground" assert_contains "${EXPERIMENT_LOOP_SKILL}" '`run_in_background: false`'

printf 'Test: dashboard generation\n'
TEMPORARY_DIRECTORY="$(mktemp -d)"
cleanup() {
  rm -rf "${TEMPORARY_DIRECTORY}"
}
trap cleanup EXIT

ORIGINAL_DIRECTORY="$(pwd)"
cd "${TEMPORARY_DIRECTORY}"
mkdir -p .autoresearch
printf '%s' '{"goal":"test goal"}' > .autoresearch/experiments.json
# shellcheck disable=SC1090
source "${DASHBOARD_LIB}"
ar_dashboard_generate
assert "injects dashboard data" assert_contains "${AR_DASHBOARD_FILE}" '"goal":"test goal"'
printf '%s' '{"goal":"g","reasoning":"moved </script> tag"}' > .autoresearch/experiments.json
ar_dashboard_generate
assert "escapes a closing script tag in the data" assert_contains "${AR_DASHBOARD_FILE}" 'moved <\/script> tag'
mkdir -p empty-bin
OPEN_OUTPUT="$(PATH="${TEMPORARY_DIRECTORY}/empty-bin" ar_page_open .autoresearch/dashboard.html)" && OPEN_STATUS=0 || OPEN_STATUS=$?
assert "page open succeeds with no opener" test "${OPEN_STATUS}" -eq 0
assert "page open prints an absolute file URL" bash -c '[[ "$1" == "Page: file:///"*"/.autoresearch/dashboard.html" ]]' _ "${OPEN_OUTPUT}"
cd "${ORIGINAL_DIRECTORY}"

EVAL_CHECK_LIB="${PLUGIN_DIR}/lib/eval-check.sh"
EVAL_CHECK_FIXTURES="${PLUGIN_DIR}/tests/fixtures/eval-check"

assert_exit_code() {
  local expected_code="$1"
  shift
  local actual_code=0
  "$@" >/dev/null 2>&1 || actual_code=$?
  [ "${actual_code}" -eq "${expected_code}" ]
}

new_eval_project() {
  local project_dir="${TEMPORARY_DIRECTORY}/$1"
  mkdir -p "${project_dir}"
  cp -R "${EVAL_CHECK_FIXTURES}/project/." "${project_dir}/"
  printf '%s' "${project_dir}"
}

printf 'Test: known answers\n'
# shellcheck disable=SC1090
source "${EVAL_CHECK_LIB}"
cd "$(new_eval_project answers-project)"
SIZE_ANSWERS="${EVAL_CHECK_FIXTURES}/answers-size"
assert "a right answer exits 0" assert_exit_code 0 \
  ar_eval_answers "${SIZE_ANSWERS}" 'bash eval/size-checked.sh' size lower_is_better
assert "a wrong answer exits 1" assert_exit_code 1 \
  ar_eval_answers "${SIZE_ANSWERS}" 'bash eval/size.sh' size lower_is_better
assert "the wrong answer is marked wrong in the JSON" bash -c \
  'source "$1" && answers_json="$(ar_eval_answers "$2" "bash eval/size.sh" size lower_is_better 2>/dev/null)" || true; printf "%s" "${answers_json}" | python3 -c "import json,sys; d=json.load(sys.stdin); a=d[\"answers\"][0]; sys.exit(0 if (a[\"name\"], a[\"actual\"], a[\"right\"], d[\"right\"], d[\"total\"]) == (\"null-empty\", \"better\", False, 0, 1) else 1)"' \
  _ "${EVAL_CHECK_LIB}" "${SIZE_ANSWERS}"
assert "no-score counts as right for worse" assert_exit_code 0 \
  ar_eval_answers "${SIZE_ANSWERS}" 'bash eval/crash-on-empty.sh' size lower_is_better
assert "the target is byte-identical after an eval that exits non-zero" \
  cmp -s notes.md "${EVAL_CHECK_FIXTURES}/project/notes.md"
assert "a pass eval grades a fail answer right" assert_exit_code 0 \
  ar_eval_answers "${EVAL_CHECK_FIXTURES}/answers-pass" 'bash eval/heading.sh'
assert "an eval that cannot tell the answer from the target is wrong" assert_exit_code 1 \
  ar_eval_answers "${SIZE_ANSWERS}" 'echo "size: 5"' size lower_is_better
mkdir -p "${TEMPORARY_DIRECTORY}/answers-dotdot/null-link"
printf 'worse\n' > "${TEMPORARY_DIRECTORY}/answers-dotdot/null-link/expect"
ln -s ../../outside.md "${TEMPORARY_DIRECTORY}/answers-dotdot/null-link/notes.md"
assert "a .. path exits 2" assert_exit_code 2 \
  ar_eval_answers "${TEMPORARY_DIRECTORY}/answers-dotdot" 'bash eval/size-checked.sh' size lower_is_better
mkdir -p "${TEMPORARY_DIRECTORY}/answers-absolute/null-link"
printf 'worse\n' > "${TEMPORARY_DIRECTORY}/answers-absolute/null-link/expect"
ln -s /etc/hosts "${TEMPORARY_DIRECTORY}/answers-absolute/null-link/notes.md"
assert "an absolute path exits 2" assert_exit_code 2 \
  ar_eval_answers "${TEMPORARY_DIRECTORY}/answers-absolute" 'bash eval/size-checked.sh' size lower_is_better
mkdir -p "${TEMPORARY_DIRECTORY}/outside" "${TEMPORARY_DIRECTORY}/answers-escape/null-out/out"
ln -s "${TEMPORARY_DIRECTORY}/outside" out
printf 'worse\n' > "${TEMPORARY_DIRECTORY}/answers-escape/null-out/expect"
: > "${TEMPORARY_DIRECTORY}/answers-escape/null-out/out/written.md"
assert "a target outside the project exits 2" assert_exit_code 2 \
  ar_eval_answers "${TEMPORARY_DIRECTORY}/answers-escape" 'bash eval/size-checked.sh' size lower_is_better
assert "nothing is written outside the project" test ! -e "${TEMPORARY_DIRECTORY}/outside/written.md"
assert "a missing metric for better or worse exits 2" assert_exit_code 2 \
  ar_eval_answers "${SIZE_ANSWERS}" 'bash eval/size-checked.sh'
mkdir -p "${TEMPORARY_DIRECTORY}/answers-new-folder/null-new/added"
printf 'worse\n' > "${TEMPORARY_DIRECTORY}/answers-new-folder/null-new/expect"
: > "${TEMPORARY_DIRECTORY}/answers-new-folder/null-new/notes.md"
printf 'extra\n' > "${TEMPORARY_DIRECTORY}/answers-new-folder/null-new/added/extra.md"
ar_eval_answers "${TEMPORARY_DIRECTORY}/answers-new-folder" 'bash eval/size-checked.sh' size lower_is_better >/dev/null 2>&1 || true
assert "a folder made for a new answer file is removed after the run" test ! -e added
SLOW_ANSWERS="${TEMPORARY_DIRECTORY}/answers-slow"
mkdir -p "${SLOW_ANSWERS}/null-empty"
printf 'worse\n' > "${SLOW_ANSWERS}/null-empty/expect"
: > "${SLOW_ANSWERS}/null-empty/notes.md"
ar_eval_answers "${SLOW_ANSWERS}" 'if [ ! -s notes.md ]; then sleep 10; fi; bash eval/size-checked.sh' size lower_is_better >/dev/null 2>&1 &
SLOW_RUN_PID=$!
for _ in $(seq 100); do [ -s notes.md ] || break; sleep 0.1; done
pkill -TERM -f "answers ${SLOW_ANSWERS}" || true
wait "${SLOW_RUN_PID}" 2>/dev/null || true
assert "the target is byte-identical after SIGTERM during a run" \
  cmp -s notes.md "${EVAL_CHECK_FIXTURES}/project/notes.md"
cd "${ORIGINAL_DIRECTORY}"

printf 'Test: eval noise\n'
mkdir -p "${TEMPORARY_DIRECTORY}/noise-state"
assert "three runs of 10, 12, and 11 give the spread 2" bash -c \
  'source "$1" && ar_eval_noise "bash \"$2\" \"$3\"" score 3 | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if d[\"values\"] == [10, 12, 11] and d[\"spread\"] == 2 else 1)"' \
  _ "${EVAL_CHECK_LIB}" "${EVAL_CHECK_FIXTURES}/noise.sh" "${TEMPORARY_DIRECTORY}/noise-state"

printf 'Test: eval guard\n'
cd "$(new_eval_project guard-project)"
mkdir -p .autoresearch
printf '# Experiment Program\n' > .autoresearch/program.md
ar_eval_fingerprint eval/size.sh .autoresearch/program.md
assert "unchanged eval files exit 0" assert_exit_code 0 ar_eval_guard
printf '# changed\n' >> eval/size.sh
GUARD_OUTPUT="$(ar_eval_guard 2>&1)" && GUARD_STATUS=0 || GUARD_STATUS=$?
assert "a changed eval file exits 1" test "${GUARD_STATUS}" -eq 1
assert "the guard names the changed file" bash -c '[[ "$1" == *"eval/size.sh"* ]]' _ "${GUARD_OUTPUT}"
assert "the guard does not name an unchanged file" bash -c '[[ "$1" != *"program.md"* ]]' _ "${GUARD_OUTPUT}"
assert "a missing fingerprint exits 2" bash -c \
  'cd "$1" && rm -f .autoresearch/eval-fingerprint.txt && source "$2" && { ar_eval_guard >/dev/null 2>&1 && guard_status=0 || guard_status=$?; [ "${guard_status}" -eq 2 ]; }' \
  _ "$(pwd)" "${EVAL_CHECK_LIB}"
cd "${ORIGINAL_DIRECTORY}"

printf 'Test: eval-design skill text\n'
EVAL_DESIGN_SKILL="${PLUGIN_DIR}/skills/eval-design/SKILL.md"
assert "skill has a name and a description" bash -c \
  'grep -q "^name: eval-design$" "$1" && grep -q "^description: " "$1"' _ "${EVAL_DESIGN_SKILL}"
for decision_id in T0 T1 T2 T3 T4 T5 T6 T7 T8 T9; do
  assert "skill walks decision ${decision_id}" grep -q "^### ${decision_id} " "${EVAL_DESIGN_SKILL}"
done
assert "skill runs the known answers" assert_contains "${EVAL_DESIGN_SKILL}" 'ar_eval_answers'
assert "skill measures the noise" assert_contains "${EVAL_DESIGN_SKILL}" 'ar_eval_noise'
assert "skill counts N runs as consecutive full marks on one frozen version" \
  assert_contains "${EVAL_DESIGN_SKILL}" 'N consecutive runs on one frozen version of the target, and each run scores full marks'
assert "skill resets the run count on any change to the target" \
  assert_contains "${EVAL_DESIGN_SKILL}" 'any change to the target resets the count to 0'
assert "skill has a fresh subagent grade each run" \
  assert_contains "${EVAL_DESIGN_SKILL}" 'let another fresh subagent grade it'
assert "skill reports the score of each run" \
  assert_contains "${EVAL_DESIGN_SKILL}" 'Report the score of each run'

printf 'Test: improve-agent text\n'
IMPROVE_AGENT_COMMAND="${PLUGIN_DIR}/commands/improve-agent.md"
assert "improve-agent has a description" grep -q '^description: ' "${IMPROVE_AGENT_COMMAND}"
assert "improve-agent loads the eval-design skill" \
  assert_contains "${IMPROVE_AGENT_COMMAND}" '${CLAUDE_PLUGIN_ROOT}/skills/eval-design/SKILL.md'
assert "improve-agent hands off to improve" \
  assert_contains "${IMPROVE_AGENT_COMMAND}" '${CLAUDE_PLUGIN_ROOT}/commands/improve.md'
assert "improve-agent does not start the loop on a wrong known answer" \
  assert_contains "${IMPROVE_AGENT_COMMAND}" 'do not start the loop'

printf 'Test: improve text\n'
PROGRAM_TEMPLATE="${PLUGIN_DIR}/templates/program.template.md"
assert "improve asks for the eval files" assert_contains "${IMPROVE_COMMAND}" '**Eval files:**'
assert "improve refuses a target that is an eval file" assert_contains "${IMPROVE_COMMAND}" 'A target cannot be an eval file'
assert "improve starts the loop with ar_loop init" assert_contains "${IMPROVE_COMMAND}" 'ar_loop init'
assert "improve asks for the best possible score" assert_contains "${IMPROVE_COMMAND}" '**Best possible score'
assert "improve does not start without headroom" assert_contains "${IMPROVE_COMMAND}" 'No headroom'
for removed_lib in eval.sh judge.sh snapshot.sh experiment-log.sh; do
  assert "no prompt names the removed ${removed_lib}" bash -c '! grep -Rqw -- "lib/$1" "$2/commands" "$2/agents" "$2/skills"' _ "${removed_lib}" "${PLUGIN_DIR}"
done
assert "improve hints at improve-agent for a skill, agent, or plugin target" \
  assert_contains "${IMPROVE_COMMAND}" '`/autoresearch:improve-agent` designs and tests the eval first'
assert "the experimenter never edits a target or an eval file" assert_contains "${EXPERIMENTER_AGENT}" 'Never edit a target file, an eval file'
assert "program.md lists the eval files" assert_contains "${PROGRAM_TEMPLATE}" '## Eval Files'
assert "program.md says to stop the loop before an edit" \
  assert_contains "${PROGRAM_TEMPLATE}" 'To change the experiment, stop the loop, edit this file, and run improve again.'

# Claude Code's Bash tool runs the user's login shell, often zsh, which has no
# BASH_SOURCE. Each lib must still find its siblings from outside the plugin.
printf 'Test: libs load from zsh outside the plugin\n'
if command -v zsh >/dev/null 2>&1; then
  for lib_name in common dashboard loop eval-check; do
    assert "${lib_name}.sh resolves the plugin dir under zsh" bash -c \
      'cd "$1" && zsh -c "source \"\$1\" 2>/dev/null && [ \"\$AR_PLUGIN_DIR\" = \"\$2\" ]" _ "$2" "$3"' \
      _ "${TEMPORARY_DIRECTORY}" "${PLUGIN_DIR}/lib/${lib_name}.sh" "${PLUGIN_DIR}"
  done
  assert "ar_loop runs under zsh" bash -c \
    'cd "$1" && zsh -c "source \"\$1\" 2>/dev/null && { ar_loop status 2>&1 || true; } | grep -q \"Run ar_loop init first\"" _ "$2"' \
    _ "${TEMPORARY_DIRECTORY}/empty-bin" "${PLUGIN_DIR}/lib/loop.sh"
else
  printf '  SKIP  zsh not installed\n'
fi

printf '\nPassed: %s  Failed: %s\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
