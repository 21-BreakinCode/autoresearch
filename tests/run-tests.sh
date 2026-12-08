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

printf 'Test: Artifact dashboard lifecycle instructions\n'
assert "improve allows Artifact" assert_frontmatter_tool "${IMPROVE_COMMAND}" "allowed-tools" "Artifact"
assert "harness-improvement allows Artifact" assert_frontmatter_tool "${HARNESS_IMPROVEMENT_COMMAND}" "allowed-tools" "Artifact"
assert "improve publishes the initial dashboard" assert_contains "${IMPROVE_COMMAND}" 'Call Artifact with:'
assert "improve initial publish uses dashboard path" assert_contains "${IMPROVE_COMMAND}" 'file_path`: `.autoresearch/dashboard.html`'
assert "improve initial publish uses required favicon" assert_contains "${IMPROVE_COMMAND}" 'favicon`: `📈`'
assert "improve initial publish uses required title" assert_contains "${IMPROVE_COMMAND}" 'title`: `Autoresearch Dashboard`'
assert "improve initial publish uses required description" assert_contains "${IMPROVE_COMMAND}" 'Live progress for the current autoresearch improvement run.'
assert "improve stops on initial Artifact failure" assert_contains "${IMPROVE_COMMAND}" 'If the initial Artifact publish fails, stop and report the error. Do not proceed to the loop.'
assert "improve reads the dashboard before publishing" assert_contains "${IMPROVE_COMMAND}" 'Read the complete `.autoresearch/dashboard.html` with Read before you call Artifact.'
assert "harness-improvement publishes the initial dashboard" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'Call Artifact with:'
assert "harness-improvement initial publish uses dashboard path" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'file_path`: `.autoresearch/dashboard.html`'
assert "harness-improvement initial publish uses required favicon" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'favicon`: `📈`'
assert "harness-improvement initial publish uses required title" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'title`: `Autoresearch Dashboard`'
assert "harness-improvement initial publish uses required description" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'Live progress for the current autoresearch improvement run.'
assert "harness-improvement stops on initial Artifact failure" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'If the initial Artifact publish fails, stop and report the error. Do NOT proceed.'
assert "harness-improvement reads the dashboard before publishing" assert_contains "${HARNESS_IMPROVEMENT_COMMAND}" 'Read the complete `.autoresearch/dashboard.html` with Read before you call Artifact.'
assert "loop updates the stable dashboard path" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'file_path`: `.autoresearch/dashboard.html`'
assert "loop updates the stable dashboard URL" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'url`: `<dashboard_url>`'
assert "loop keeps the dashboard favicon" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'favicon`: `📈`'
assert "loop retries a publish failure once" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'retry once'
assert "loop reads the dashboard before publishing" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'Read the complete `.autoresearch/dashboard.html` with Read before you call Artifact.'
assert "loop updates after normal iterations" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'After generation succeeds, follow the Dashboard Artifact Update procedure.'
assert "loop updates after research regeneration" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'then follow the Dashboard Artifact Update procedure'
assert "loop updates after final completion" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'Follow the Dashboard Artifact Update procedure after this final generation.'
assert "loop reports the Artifact URL" assert_contains "${EXPERIMENT_LOOP_SKILL}" 'Dashboard: <dashboard_url>'
assert "loop has no auto-refresh instructions" assert_not_contains "${EXPERIMENT_LOOP_SKILL}" 'auto-refresh'
assert "experimenter can use Artifact" assert_frontmatter_tool "${EXPERIMENTER_AGENT}" "tools" "Artifact"
assert "experimenter can spawn judges" assert_frontmatter_tool "${EXPERIMENTER_AGENT}" "tools" "Agent"
assert "loop runs judges in the foreground" assert_contains "${EXPERIMENT_LOOP_SKILL}" '`run_in_background: false`'
assert "experimenter uses the passed URL for updates" assert_contains "${EXPERIMENTER_AGENT}" 'url: <dashboard_url>` and `favicon: 📈'
assert "experimenter reads the fallback dashboard before publishing" assert_contains "${EXPERIMENTER_AGENT}" 'Read the complete `.autoresearch/dashboard.html` with Read before you publish it.'
assert "experimenter falls back to one publish" assert_contains "${EXPERIMENTER_AGENT}" 'publish `.autoresearch/dashboard.html` once with Artifact using `favicon: 📈`'
assert "experimenter reuses the dashboard URL" assert_contains "${EXPERIMENTER_AGENT}" 'reuse it for every later update'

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
