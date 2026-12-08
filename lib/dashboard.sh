#!/usr/bin/env bash
# Local HTML pages for autoresearch: the run dashboard and the harness scorecard

source "$(dirname "${BASH_SOURCE[0]:-$0}")/common.sh"

# _ar_render_template <template> <data_file> <output>
# Puts the JSON of data_file in place of {{DATA_JSON}} in template.
_ar_render_template() {
  local template="$1" data_file="$2" output="$3"

  if [ ! -f "${template}" ]; then
    ar_log "ERROR: Template not found at ${template}"
    return 1
  fi

  if [ ! -f "${data_file}" ]; then
    ar_log "ERROR: Data file not found at ${data_file}"
    return 1
  fi

  if ! python3 - "${template}" "${data_file}" "${output}" <<'PYEOF'
import sys
template_path, data_path, output_path = sys.argv[1:4]
with open(template_path) as template_file:
    html = template_file.read()
with open(data_path) as data_file:
    data = data_file.read()
with open(output_path, 'w') as output_file:
    # Escape '</' so text such as '</script>' cannot end the page script early.
    output_file.write(html.replace('{{DATA_JSON}}', data.replace('</', '<\\/')))
PYEOF
  then
    ar_log "ERROR: Failed to render ${output}"
    return 1
  fi

  ar_log "Page updated: ${output}"
}

# Writes .autoresearch/dashboard.html from experiments.json
ar_dashboard_generate() {
  _ar_render_template "${AR_TEMPLATES_DIR}/dashboard.html" "${AR_EXPERIMENTS_FILE}" "${AR_DASHBOARD_FILE}"
}

# Writes .autoresearch/harness.html from harness.json
ar_harness_page_generate() {
  _ar_render_template "${AR_TEMPLATES_DIR}/harness.html" "${AR_HARNESS_FILE}" "${AR_HARNESS_PAGE_FILE}"
}

# ar_page_open <file>
# Opens the page in the default browser and prints its file:// URL.
# A missing opener (headless box) is not an error: the user opens the URL.
ar_page_open() {
  local page_path="$1"
  [[ "${page_path}" = /* ]] || page_path="${PWD}/${page_path#./}"

  if command -v open >/dev/null 2>&1; then
    open "${page_path}" >/dev/null 2>&1 || true
  elif command -v xdg-open >/dev/null 2>&1; then
    xdg-open "${page_path}" >/dev/null 2>&1 || true
  fi

  echo "Page: file://${page_path}"
}
