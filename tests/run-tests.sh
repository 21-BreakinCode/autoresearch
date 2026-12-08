#!/usr/bin/env bash
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="${PLUGIN_DIR}/templates/dashboard.html"
HARNESS_TEMPLATE="${PLUGIN_DIR}/templates/harness.html"
DASHBOARD_LIB="${PLUGIN_DIR}/lib/dashboard.sh"
IMPROVE_COMMAND="${PLUGIN_DIR}/commands/improve.md"
HARNESS_IMPROVEMENT_COMMAND="${PLUGIN_DIR}/commands/harness-improvement.md"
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
assert "harness page template exists" test -f "${HARNESS_TEMPLATE}"
assert "harness page takes data" assert_contains "${HARNESS_TEMPLATE}" '{{DATA_JSON}}'
assert "harness page handles no improvements" assert_contains "${HARNESS_TEMPLATE}" 'No fixes needed'
assert "harness page has no remote assets" bash -c 'test -f "$1" && ! grep -Eq "https?://|//cdn\." "$1"' _ "${HARNESS_TEMPLATE}"

printf 'Test: local page lifecycle instructions\n'
HARNESS_CHECK_COMMAND="${PLUGIN_DIR}/commands/harness-check.md"
assert_no_frontmatter_tool() {
  ! assert_frontmatter_tool "$@"
}
assert "improve does not allow Artifact" assert_no_frontmatter_tool "${IMPROVE_COMMAND}" "allowed-tools" "Artifact"
assert "harness-improvement does not allow Artifact" assert_no_frontmatter_tool "${HARNESS_IMPROVEMENT_COMMAND}" "allowed-tools" "Artifact"
assert "experimenter does not use Artifact" assert_no_frontmatter_tool "${EXPERIMENTER_AGENT}" "tools" "Artifact"
for instruction_file in "${IMPROVE_COMMAND}" "${HARNESS_IMPROVEMENT_COMMAND}" "${HARNESS_CHECK_COMMAND}" "${EXPERIMENT_LOOP_SKILL}" "${EXPERIMENTER_AGENT}"; do
  assert "$(basename "${instruction_file}") never names Artifact" assert_not_contains "${instruction_file}" 'Artifact'
  assert "$(basename "${instruction_file}") has no dashboard URL" assert_not_contains "${instruction_file}" '<dashboard_url>'
done
assert "improve opens the dashboard" assert_contains "${IMPROVE_COMMAND}" 'ar_page_open "${AR_DASHBOARD_FILE}"'
assert "harness-improvement opens the dashboard" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'ar_page_open "${AR_DASHBOARD_FILE}"'
assert "harness-check writes its page" assert_contains "${HARNESS_CHECK_COMMAND}" 'ar_harness_page_generate'
assert "harness-check opens its page" assert_contains "${HARNESS_CHECK_COMMAND}" 'ar_page_open "${AR_HARNESS_PAGE_FILE}"'
assert "loop reports the local dashboard" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'Dashboard: file://'
assert "experimenter has writing rules" assert_contains "${EXPERIMENTER_AGENT}" '## Writing rules'
assert "experimenter tags facts" assert_contains "${EXPERIMENTER_AGENT}" 'FACT:'
assert "experimenter tags guesses" assert_contains "${EXPERIMENTER_AGENT}" 'ASSUME:'
assert "loop marks an error stop" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'ar_log_set_status "error"'
assert "loop marks a stop that waits for the user" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'ar_log_set_status "paused"'
assert "needs-you text points to the chat" assert_contains "${TEMPLATE}" 'The chat has the reason.'
assert "expanded rows survive the reload" assert_contains "${TEMPLATE}" "sessionStorage.setItem('openRows'"
assert "harness page handles no scored category" assert_contains "${HARNESS_TEMPLATE}" 'No category could be scored.'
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
assert "harness page fails without harness.json" assert_fails ar_harness_page_generate
printf '%s' '{"project":"demo","overall_score": 72,"probes":{},"improvements":[{"rank":1,"category":"lint","score":60,"impact":40,"description":"Fix 3 findings in lint","estimated_iterations":2}]}' > .autoresearch/harness.json
ar_harness_page_generate
assert "injects harness data" assert_contains "${AR_HARNESS_PAGE_FILE}" '"overall_score": 72'
mkdir -p empty-bin
OPEN_OUTPUT="$(PATH="${TEMPORARY_DIRECTORY}/empty-bin" ar_page_open .autoresearch/dashboard.html)" && OPEN_STATUS=0 || OPEN_STATUS=$?
assert "page open succeeds with no opener" test "${OPEN_STATUS}" -eq 0
assert "page open prints an absolute file URL" bash -c '[[ "$1" == "Page: file:///"*"/.autoresearch/dashboard.html" ]]' _ "${OPEN_OUTPUT}"
cd "${ORIGINAL_DIRECTORY}"

# Claude Code's Bash tool runs the user's login shell, often zsh, which has no
# BASH_SOURCE. Each lib must still find its siblings from outside the plugin.
printf 'Test: libs load from zsh outside the plugin\n'
if command -v zsh >/dev/null 2>&1; then
  for lib_name in common eval experiment-log dashboard judge probes harness build; do
    assert "${lib_name}.sh resolves the plugin dir under zsh" bash -c \
      'cd "$1" && zsh -c "source \"\$1\" 2>/dev/null && [ \"\$AR_PLUGIN_DIR\" = \"\$2\" ]" _ "$2" "$3"' \
      _ "${TEMPORARY_DIRECTORY}" "${PLUGIN_DIR}/lib/${lib_name}.sh" "${PLUGIN_DIR}"
  done
  assert "judge.sh loads snapshot.sh under zsh" bash -c \
    'cd "$1" && zsh -c "source \"\$1\" 2>/dev/null && whence ar_snapshot_save >/dev/null" _ "$2"' \
    _ "${TEMPORARY_DIRECTORY}" "${PLUGIN_DIR}/lib/judge.sh"
  assert "build.sh finds its templates under zsh" bash -c \
    'cd "$1" && [ "$(zsh -c "source \"\$1\" 2>/dev/null && ar_harness_templates_dir" _ "$2")" = "$3" ]' \
    _ "${TEMPORARY_DIRECTORY}" "${PLUGIN_DIR}/lib/build.sh" "${PLUGIN_DIR}/templates/harness-components"
else
  printf '  SKIP  zsh not installed\n'
fi

printf '\nPassed: %s  Failed: %s\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
