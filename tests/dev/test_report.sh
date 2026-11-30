# shellcheck shell=bash
# Tests of the report sections of the sync commands

test_report_section_items() {
  assert_eq "  None" "$(section_items "")"
  assert_eq "  No issues" "$(section_items "" "No issues")"
  assert_eq "Files:
  a
  b" "$(print_section Files $'a\nb')"
}

test_report_indent_tool_output() {
  assert_eq $'    a\r    b\n    c\n\n    d' "$(printf 'a\rb\nc\n\nd' | indent_tool_output 2>/dev/null)"
}

# shellcheck disable=SC2329
test_report_with_indented_stderr() {
  tool() {
    echo result
    printf 'progress 1\rprogress 2\n' >&2
    return 3
  }
  local output status=0
  output="$(with_indented_stderr tool 2>stderr)" || status=$?
  assert_eq 3 "$status"
  assert_eq result "$output"
  assert_eq $'    progress 1\r    progress 2' "$(cat stderr)"
}

# shellcheck disable=SC2034
test_report_check_refusals() {
  work_dir=""
  opt_allow=""
  init_refusals
  add_refusal dirty "source: repo: 1 changed file"
  add_refusal running "the container is running" not-allowable
  local output status=0
  output="$(check_refusals handoff 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_eq "Refused:
  dirty                source: repo: 1 changed file
  running              the container is running
[dev] Error: the handoff refuses" "$output"
}

# Stub the cluster access of "project status" for a project with no checkouts in the directory root
# shellcheck disable=SC2034,SC2329
setup_project_status() {
  work_dir=""
  opt_allow=""
  opt_side=""
  stub_running=false
  stub_startup_status=""
  mkdir -p root
  require_setup() { :; }
  require_project() { :; }
  project_document() { printf 'project:\n  checkouts: []\nfiles:\n  - pattern: notes/**\n    strategy: left\n'; }
  project_running() { [[ "$stub_running" == true ]]; }
  lost_file_rows() { echo ".local/state/lesshst"; }
  startup_hook_status() { printf '%s' "$stub_startup_status"; }
  user_home() { echo /home/tk; }
  current_side() { echo ctx/ns; }
  open_project_endpoint() { printf -v "$2" '%s' "$(local_endpoint "$PWD/root")"; }
}

test_report_status_ready() {
  setup_project_status
  write_file root/notes/a.md a
  write_file root/tmp/out.csv x
  local output
  output="$(cmd_project_status demo 2>/dev/null)"
  assert_eq "State:
  Stopped
Ephemeral files (relative to /home/tk):
  None
Checkouts:
  No issues
Untracked files (no project sync rules):
  tmp/out.csv                                  untracked
Unmatched state files (no project state rules):
  None
Handoff:
  Ready from ctx/ns" "$output"
}

# shellcheck disable=SC2329
test_report_status_unmatched_state() {
  setup_project_status
  project_document() { printf 'project:\n  checkouts: []\nfiles: []\nstate:\n  - name: nvim\n    files:\n      - pattern: shada/**\n        strategy: left\n  - name: mise\n'; }
  project_state_endpoint() { local_endpoint "$PWD/state"; }
  write_file state/nvim/shada/main.shada x
  write_file state/nvim/log x
  write_file state/mise/a/1 x
  write_file state/mise/a/2 x
  write_file state/other/x x
  local output
  output="$(cmd_project_status demo 2>/dev/null)"
  assert_contains "$output" "Unmatched state files (no project state rules):
  mise/a/                                      2 files differ
  nvim/log                                     untracked
Handoff:"
}

# shellcheck disable=SC2329
test_report_status_reads_no_file_content() {
  setup_project_status
  write_file root/tmp/out.csv x
  local real_endpoint_exec
  real_endpoint_exec="$(declare -f endpoint_exec)"
  eval "real_${real_endpoint_exec}"
  endpoint_exec() {
    printf '%s\n' "$*" >>calls
    real_endpoint_exec "$@"
  }
  cmd_project_status demo >/dev/null 2>&1
  assert_not_contains "$(cat calls)" " records "
  assert_contains "$(cat calls)" " scan-project "
}

# shellcheck disable=SC2329
test_report_status_option_drift() {
  setup_project_status
  setup_vcs
  push_branches main
  jj git clone --quiet "$remote_url" root/repo 2>/dev/null
  project_document() {
    printf 'project:\n  checkouts:\n    - path: repo\n      vcs: jj\n      url: %s\n      options:\n        track: [main]\nfiles: []\n' "$remote_url"
  }
  local output
  output="$(cmd_project_status demo 2>/dev/null)"
  assert_contains "$output" "Checkouts:
  repo         options          warn     remotes.\"origin\".auto-track-bookmarks is unset, expected \"(main)\": run \"dev project checkout sync --project demo --path repo\"
Untracked files"
  assert_contains "$output" "Handoff:
  Ready from ctx/ns"
}

test_report_status_blocked() {
  setup_project_status
  stub_running=true
  write_file root/HEAD x
  local output
  output="$(cmd_project_status demo 2>&1)"
  assert_eq "State:
  Running
Startup hook:
  None
Ephemeral files (relative to /home/tk):
  .local/state/lesshst
Checkouts:
  No issues
Untracked files (no project sync rules):
  HEAD                                         untracked
Unmatched state files (no project state rules):
  None
Handoff:
  Blocked from ctx/ns
    running              the container is running: run \"dev project stop --project demo\"" "$output"
}

# shellcheck disable=SC2034,SC2329
test_report_status_startup_hook() {
  setup_project_status
  stub_running=true
  stub_startup_status=3
  assert_contains "$(cmd_project_status demo 2>&1)" "Startup hook:
  Failed (exit 3): run \"dev project logs --project demo\""
  stub_startup_status=0
  assert_contains "$(cmd_project_status demo 2>&1)" "Startup hook:
  OK"
  stub_startup_status=""
  project_document() { printf 'project:\n  hooks: {startup: x}\nfiles: []\n'; }
  assert_contains "$(cmd_project_status demo 2>&1)" "Startup hook:
  Running"
}

# shellcheck disable=SC2329
test_report_status_indents_the_scan_output() {
  setup_project_status
  endpoint_exec() { echo "No snapshot needed." >&2; }
  local output
  output="$(cmd_project_status demo 2>&1)"
  assert_contains "$output" "Untracked files (no project sync rules):
    No snapshot needed.
  None"
}

test_report_engine_run_indents_the_scan_output() {
  state_config 'zsh/**=left'
  write_file left/zsh/a a
  mkdir -p right
  local output
  output="$(engine_run merge "$(local_endpoint "$PWD/left")" "$(local_endpoint "$PWD/right")" state 2>&1)"
  assert_eq "Files:
    Scanning local:$PWD/left and local:$PWD/right" "$output"
}

# shellcheck disable=SC2329
test_report_status_continues_after_a_failed_check() {
  setup_project_status
  project_document() { printf 'project:\n  checkouts: [{path: repo, vcs: git, url: u}]\nfiles: []\n'; }
  local real_endpoint_exec
  real_endpoint_exec="$(declare -f endpoint_exec)"
  eval "real_${real_endpoint_exec}"
  endpoint_exec() {
    if [[ "$2" == checks ]]; then
      echo "ssh: Could not resolve hostname" >&2
      return 1
    fi
    real_endpoint_exec "$@"
  }
  write_file root/tmp/out.csv x
  local output status=0
  output="$(cmd_project_status demo 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_contains "$output" "Checkouts:
    ssh: Could not resolve hostname
  Check failed: cannot check the checkouts of ctx/ns
Untracked files (no project sync rules):"
  assert_not_contains "$output" "No issues"
  assert_contains "$output" "tmp/out.csv"
  assert_contains "$output" "Handoff:
  Blocked from ctx/ns
    check-failed         cannot check the checkouts of ctx/ns
[dev] Error: the checkout checks failed"
}

# shellcheck disable=SC2034,SC2329
test_report_failed_check_stops_other_commands() {
  work_dir=""
  opt_allow=""
  init_refusals
  endpoint_exec() { return 1; }
  local output status=0
  output="$(report_checks_section Checkouts "$(local_endpoint "$PWD")" '{"checkouts": []}' source source 2>&1; echo after)" || status=$?
  assert_eq 1 "$status"
  assert_eq "Checkouts:
[dev] Error: cannot check the checkouts of source" "$output"
}
