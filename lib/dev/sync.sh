# shellcheck shell=bash
# Project sync: status, diff, merge and handoff

# Refusals of the current command, as "<kind> US <detail> US <override> RS" records
refusals_file=""

init_refusals() {
  ensure_work_dir
  refusals_file="$work_dir/refusals"
  : >"$refusals_file"
}

# Record a refusal, unless --allow names its kind
# Usage: add_refusal <kind> <detail> [<override>]
# <override> is "allowable" (the default: --allow <kind> overrides the refusal), "not-allowable",
# or the option that overrides the refusal, which the caller checks.
add_refusal() {
  local kind="$1"
  local detail="$2"
  local override="${3:-allowable}"
  if [[ "$override" == allowable ]] && list_contains "$opt_allow" "$kind"; then
    warn "allowed ($kind): $detail"
    return
  fi
  printf '%s%s%s%s%s%s' "$kind" "$US" "$detail" "$US" "$override" "$RS" >>"$refusals_file"
}

# Print the refusals in a "Refused" section and exit with an error if there are any
# Usage: check_refusals <operation>
check_refusals() {
  local operation="$1"
  [[ -s "$refusals_file" ]] || return 0
  print_section Refused "$(refusal_rows)"
  die_refused "$operation"
}

# Print the refusals as rows of "<kind> <detail>"
refusal_rows() {
  local kind detail
  while IFS="$US" read -r -d "$RS" kind detail _; do
    printf '%-20s %s\n' "$kind" "$detail"
  done <"$refusals_file"
}

# Exit with an error for the refusals, with the options that override them
# Usage: die_refused <operation>
die_refused() {
  local operation="$1"
  local kind override kinds="" flags="" fixed=false
  while IFS="$US" read -r -d "$RS" kind _ override; do
    case "$override" in
      allowable) list_contains "$kinds" "$kind" || kinds="${kinds:+$kinds,}$kind" ;;
      not-allowable) fixed=true ;;
      *) list_contains "$flags" "$override" || flags="${flags:+$flags,}$override" ;;
    esac
  done <"$refusals_file"
  local overrides=()
  [[ -z "$flags" ]] || overrides+=("${flags//,/ }")
  [[ -z "$kinds" ]] || overrides+=("--allow $kinds")
  if [[ "$fixed" == false && ${#overrides[@]} -gt 0 ]]; then
    die "the $operation refuses. Fix the findings, or override them with ${overrides[*]}"
  fi
  die "the $operation refuses"
}

# Set to true to report a failed checkout check in its section and continue, instead of exiting
report_check_failures=false

# Report a failed checkout check, or exit with an error unless report_check_failures is true
# A reported failure prints a section item, records a check-failed refusal and marks the command as
# failed for exit_on_check_failures.
check_failed() {
  local detail="$1"
  [[ "$report_check_failures" == true ]] || die "$detail"
  echo "Check failed: $detail"
  add_refusal check-failed "$detail" not-allowable
  printf '%s\n' "$detail" >>"$work_dir/check-failures"
}

# Exit with an error if check_failed reported a failure
exit_on_check_failures() {
  [[ ! -s "$work_dir/check-failures" ]] || die "the checkout checks failed"
}

# Print "<checkout> US <kind> US <severity> US <detail> RS" finding records, and record their refusals
# Usage: report_findings <findings> <label> <refusal-mode>
# <refusal-mode> is "source" (refusals of the finding kinds), "target" (refusals of kind
# target-loss), "sync" (refusals of the finding kinds, and of moves that are not fast-forwards
# unless --force) or "report" (no refusals).
report_findings() {
  local findings="$1"
  local label="$2"
  local mode="$3"
  local checkout kind severity detail
  while IFS="$US" read -r -d "$RS" checkout kind severity detail; do
    printf '%-12s %-16s %-8s %s\n' "$checkout" "$kind" "$severity" "$detail"
    if [[ "$mode" == sync && "$kind" == non-fast-forward && "$opt_force" == false ]]; then
      add_refusal non-fast-forward "$label: $checkout: $detail" --force
    fi
    [[ "$severity" == refuse ]] || continue
    case "$mode" in
      source|sync) add_refusal "$kind" "$label: $checkout: $detail" ;;
      target) add_refusal target-loss "$label: $checkout: $kind: $detail" ;;
    esac
  done < <(printf '%s' "$findings")
}

# Print a section with the findings of the adapter checks and the external worktrees of a project
# replica. With <project>, also print the differences between the checkout options and the
# repository config. The output of the VCS tools appears below the header.
# Usage: report_checks_section <title> <endpoint> <definition> <label> <refusal-mode> [<project>]
report_checks_section() {
  local title="$1"
  local endpoint="$2"
  local definition="$3"
  local label="$4"
  local mode="$5"
  local project="${6:-}"
  section_header "$title"
  local items
  items="$(
    report_checks "$endpoint" "$definition" "$label" "$mode"
    report_external_worktrees "$endpoint" "$definition" "$label" "$mode"
    if [[ -n "$project" ]]; then
      report_option_checks "$endpoint" "$definition" "$label" "$project"
    fi
  )" || exit 1
  section_items "$items" "No issues"
}

# Run the adapter checks of a project replica, and print the findings
# Usage: report_checks <endpoint> <definition> <label> <refusal-mode>
report_checks() {
  local endpoint="$1"
  local definition="$2"
  local label="$3"
  local mode="$4"
  local checks
  if ! checks="$(with_indented_stderr call_with_lines endpoint_exec "$endpoint" checks "$(endpoint_root "$endpoint")" -- checkout_url_args "$definition")"; then
    check_failed "cannot check the checkouts of $label"
    return
  fi
  report_findings "$checks" "$label" "$mode"
}

# Print the differences between the checkout options of a project definition and the repository
# config of a project replica, with the command that applies the options. Records no refusals.
# Usage: report_option_checks <endpoint> <definition> <label> <project>
report_option_checks() {
  local endpoint="$1"
  local definition="$2"
  local label="$3"
  local project="$4"
  local checks
  if ! checks="$(with_indented_stderr call_with_lines endpoint_exec "$endpoint" option-checks "$(endpoint_root "$endpoint")" \
    -- checkout_restore_args "$definition")"; then
    check_failed "cannot check the checkout options of $label"
    return
  fi
  local checkout kind severity detail
  while IFS="$US" read -r -d "$RS" checkout kind severity detail; do
    printf '%-12s %-16s %-8s %s: run "dev project checkout sync --project %s --path %s"\n' \
      "$checkout" "$kind" "$severity" "$detail" "$project" "$checkout"
  done < <(printf '%s' "$checks")
}

# Print the findings of a restore of manifest records on a project replica
# Usage: report_restore_checks <endpoint> <definition> <manifests-file> <label> <refusal-mode>
report_restore_checks() {
  local endpoint="$1"
  local definition="$2"
  local manifests="$3"
  local label="$4"
  local mode="$5"
  local checks
  if ! checks="$(with_indented_stderr call_with_lines endpoint_exec --stdin "$endpoint" check-restore "$(endpoint_root "$endpoint")" \
    -- checkout_url_args "$definition" <"$manifests")"; then
    check_failed "cannot check the checkouts of $label"
    return
  fi
  report_findings "$checks" "$label" "$mode"
}

# Report the worktrees outside the project root
report_external_worktrees() {
  local endpoint="$1"
  local definition="$2"
  local label="$3"
  local mode="$4"
  ensure_work_dir
  if ! endpoint_worktrees "$endpoint" "$definition" >"$work_dir/external-worktrees"; then
    check_failed "cannot list the worktrees on $(endpoint_label "$endpoint")"
    return
  fi
  local checkout worktree location
  while IFS="$US" read -r -d "$RS" checkout worktree location; do
    [[ "$location" == outside ]] || continue
    printf '%-12s %s is outside the project root\n' "$checkout" "$worktree"
    [[ "$mode" == report ]] || add_refusal external-worktree "$label: $checkout: worktree $worktree is outside the project root"
  done <"$work_dir/external-worktrees"
}

# ---------------------------------------------------------------------------
# status
# ---------------------------------------------------------------------------

# Print the files in the home directory of a running project container that a restart loses
# These are the files that changed after the container setup, outside the volumes.
lost_file_rows() {
  local name="$1"
  local home endpoint
  home="$(user_home)"
  endpoint="$(pod_endpoint "deployment/$(project_resource "$name")" dev "$home")"
  local excluded=("$home/projects" "$home/.cache") dir
  for dir in $(persisted_state_dirs) $(project_state_names "$name" | jq --raw-output '.[]'); do
    excluded+=("$home/.local/state/$dir")
  done
  local files
  files="$(endpoint_exec "$endpoint" lost-files "$home" "$SETUP_COMPLETE_MARKER" "${excluded[@]}")" \
    || die "cannot list the files of the project container of $name"
  [[ -n "$files" ]] || return 0
  printf '%s\n' "$files" | LC_ALL=C awk -v home="$home/" '
    {
      path = substr($0, length(home) + 1)
      depth = split(path, components, "/")
      if (depth == 1) {
        key = path
      } else {
        key = ""
        for (i = 1; i < depth && i <= 3; i++) key = key components[i] "/"
      }
      if (!(key in count)) order[++keys] = key
      count[key]++
      first[key] = path
    }
    END {
      for (i = 1; i <= keys; i++) {
        if (count[order[i]] > 1) printf "%-44s %d files\n", order[i], count[order[i]]
        else printf "%s\n", first[order[i]]
      }
    }
  '
}

# Print the state of the startup hook of a running project container: None, Running, OK or Failed
startup_hook_report() {
  local name="$1"
  local definition="$2"
  local status
  status="$(startup_hook_status "$name")"
  case "$status" in
    "")
      if [[ -n "$(jq --raw-output '.hooks.startup // empty' <<<"$definition")" ]]; then
        echo Running
      else
        echo None
      fi
      ;;
    0) echo OK ;;
    *) echo "Failed (exit $status): run \"dev project logs --project $name\"" ;;
  esac
}

cmd_project_status() {
  local name="$1"
  if [[ -n "$opt_side" ]]; then
    select_side "$opt_side"
  else
    require_setup
  fi
  require_project "$name"
  init_refusals
  report_check_failures=true
  local label document definition files state endpoint
  label="$(current_side)"
  document="$(project_document "$name")"
  definition="$(document_definition "$document")" || die "the project document of $name is not valid YAML"
  files="$(document_files_lines "$document")"
  state="$(document_state_json "$document")"
  local lost_files=""
  if project_running "$name"; then
    print_section State Running
    print_section "Startup hook" "$(startup_hook_report "$name" "$definition")"
    lost_files="$(lost_file_rows "$name")"
    add_refusal running "the container is running: run \"dev project stop --project $name\"" not-allowable
  else
    print_section State Stopped
  fi
  print_section "Ephemeral files (relative to $(user_home))" "$lost_files"
  open_project_endpoint "$name" endpoint
  report_checks_section Checkouts "$endpoint" "$definition" "$label" source "$name"

  engine_init
  section_header "$(unmatched_title project)"
  with_indented_stderr call_with_lines endpoint_exec "$endpoint" scan-project "$(endpoint_root "$endpoint")" \
    -- checkout_vcs_args "$definition" >"$engine_dir/left.scan" || die "cannot scan $label"
  : >"$engine_dir/right.scan"
  engine_join_names "$engine_dir/left.scan" "$engine_dir/right.scan" >"$engine_dir/paths"
  engine_resolve_project_rules "$engine_dir/paths" "$files" \
    | LC_ALL=C awk -v RS="$RS" -v FS="$US" '$2 == "none" { printf "%s%s%s%s-%s-%s", $1, FS, $4, FS, FS, RS }' \
    >"$engine_dir/unmatched"
  section_items "$(engine_print_unmatched single-side)"

  engine_init
  engine_kind=project-state
  section_header "$(unmatched_title project-state)"
  local state_endpoint names=() state_name
  state_endpoint="$(project_state_endpoint "$endpoint")"
  for state_name in $(jq --raw-output '.[].name' <<<"$state"); do
    names+=("$state_name")
  done
  with_indented_stderr endpoint_exec "$state_endpoint" scan-state "$(endpoint_root "$state_endpoint")" ${names[@]+"${names[@]}"} \
    >"$engine_dir/left.scan" || die "cannot scan the state of $label"
  : >"$engine_dir/right.scan"
  engine_join_names "$engine_dir/left.scan" "$engine_dir/right.scan" >"$engine_dir/paths"
  engine_resolve_project_state_rules "$engine_dir/paths" "$state" \
    | LC_ALL=C awk -v RS="$RS" -v FS="$US" '$2 == "none" { printf "%s%s%s%s-%s-%s", $1, FS, $4, FS, FS, RS }' \
    | sort_records >"$engine_dir/unmatched"
  section_items "$(engine_print_unmatched single-side)"
  section_header Handoff
  if [[ -s "$refusals_file" ]]; then
    section_items "Blocked from $label"
    section_items "$(section_items "$(refusal_rows)")"
  else
    section_items "Ready from $label"
  fi
  exit_on_check_failures
}

# ---------------------------------------------------------------------------
# diff and merge
# ---------------------------------------------------------------------------

# Resolve one key of the project document of two replicas
# Prints the resolved text, or records a refusal and prints nothing. The strategy and the validator
# work on the texts. The renderer prints a text as YAML for the difference report.
# Usage: resolve_control_object <key> <left-text> <right-text> <strategy> <flag> <validator> <renderer>
resolve_control_object() {
  local key="$1"
  local left="$2"
  local right="$3"
  local strategy="$4"
  local flag="$5"
  local validator="$6"
  local renderer="$7"
  if [[ "$left" == "$right" ]]; then
    printf '%s' "$left"
    return
  fi
  if [[ -z "$strategy" ]]; then
    {
      section_items "$key differs:"
      section_items "$(section_items "$(diff -u --label "left/$key" --label "right/$key" <("$renderer" "$left") <("$renderer" "$right") || true)")"
    } >&2
    add_refusal config "$key differs: use $flag <strategy>" not-allowable
    return
  fi
  is_strategy "$strategy" || die "unknown strategy: $strategy"
  local result status=0
  result="$(run_text_strategy "$strategy" "$left"$'\n' "$right"$'\n')" || status=$?
  if [[ "$status" -ne 0 ]]; then
    add_refusal config "$key: strategy $strategy exited with status $status" not-allowable
    return
  fi
  local errors
  errors="$("$validator" "$result")"
  if [[ -n "$errors" ]]; then
    add_refusal config "$key: the result of $strategy is not valid: $(printf '%s' "$errors" | tr '\n' ' ')" not-allowable
    return
  fi
  printf '%s' "$result"
}

# Select a side, check that a project exists, and print its valid project document
side_project_document() {
  local side="$1"
  local name="$2"
  select_side "$side"
  require_project "$name"
  local document
  document="$(project_document "$name")"
  validate_project_document "$name on $side" "$document"
  document="$(normalize_document "$document")"
  printf '%s\n' "$document"
}

# Resolve the project documents of two replicas, and print the resolved document
# The resolved document gets the comments of the left document and of its keys. It has a "state" key
# if either document has one.
# Usage: resolve_project_document <left-document> <right-document>
resolve_project_document() {
  local left="$1"
  local right="$2"
  if [[ "$left" == "$right" ]]; then
    printf '%s\n' "$left"
    return
  fi
  local project_yaml files state
  project_yaml="$(resolve_control_object project \
    "$(document_project_yaml "$left")" "$(document_project_yaml "$right")" \
    "$opt_config_strategy" --config-strategy project_definition_errors print_text)"
  files="$(resolve_control_object files \
    "$(document_files_lines "$left")" "$(document_files_lines "$right")" \
    "$opt_files_strategy" --files-strategy files_rules_errors files_lines_to_yaml)"
  state="$(resolve_control_object state \
    "$(document_state_lines "$left")" "$(document_state_lines "$right")" \
    "$opt_state_strategy" --state-strategy state_rules_errors state_lines_to_yaml)"
  [[ ! -s "$refusals_file" ]] || return 0
  local state_yaml=""
  if document_has_state "$left" || document_has_state "$right"; then
    state_yaml="$(state_lines_to_yaml "$state")"
  fi
  apply_key_comments "$(assemble_document "$project_yaml" "$(files_lines_to_yaml "$files")" "$state_yaml")" \
    "$(document_key_comments "$left")"
}

# Usage: cmd_project_merge <name> diff|merge
cmd_project_merge() {
  local name="$1"
  local mode="$2"
  validate_project_name "$name"
  require_sides --left "$opt_left" --right "$opt_right"
  init_refusals
  local left_document right_document
  left_document="$(side_project_document "$opt_left" "$name")"
  right_document="$(side_project_document "$opt_right" "$name")"

  local document files state
  section_header Config
  document="$(resolve_project_document "$left_document" "$right_document")"
  check_refusals "project $mode"
  validate_project_document "$name (merged)" "$document"
  section_items Resolved
  local definition
  definition="$(document_definition "$document")"
  files="$(document_files_lines "$document")"
  state="$(document_state_json "$document")"

  local left right
  select_side "$opt_left"
  if [[ "$mode" == merge ]]; then
    open_stopped_project_endpoint "$name" left
  else
    open_project_endpoint "$name" left
  fi
  select_side "$opt_right"
  if [[ "$mode" == merge ]]; then
    open_stopped_project_endpoint "$name" right
  else
    open_project_endpoint "$name" right
  fi

  [[ "$mode" == merge ]] || report_check_failures=true
  local items
  section_header "Checkouts (left, $opt_left)"
  items="$(
    report_checks "$left" "$definition" left report
    [[ "$mode" == merge ]] || report_option_checks "$left" "$definition" left "$name"
  )" || exit 1
  section_items "$items" "No issues"
  section_header "Checkouts (right, $opt_right)"
  items="$(
    report_checks "$right" "$definition" right report
    [[ "$mode" == merge ]] || report_option_checks "$right" "$definition" right "$name"
  )" || exit 1
  section_items "$items" "No issues"

  local files_engine state_engine refused=false
  call_with_lines engine_run merge "$left" "$right" project "$files" -- checkout_vcs_args "$definition"
  engine_print_plan
  files_engine="$engine_dir"
  [[ "$engine_refused" == false ]] || refused=true
  engine_run merge "$(project_state_endpoint "$left")" "$(project_state_endpoint "$right")" project-state "$state"
  engine_print_plan
  state_engine="$engine_dir"
  [[ "$engine_refused" == false ]] || refused=true
  engine_print_total "$files_engine" "$state_engine"
  [[ "$refused" == false ]] || die "the project $mode refuses"
  if [[ "$mode" != merge ]]; then
    exit_on_check_failures
    return 0
  fi

  local side stored
  for side in "$opt_left" "$opt_right"; do
    select_side "$side"
    stored="$(project_document "$name")"
    stored="$(normalize_document "$stored")"
    if [[ "$stored" != "$document" ]]; then
      log "Writing the merged config of $name to $side"
      write_project_config "$name" "$document"
      regenerate_project_deployment "$name"
      if [[ "$(document_state_names "$stored")" != "$(document_state_names "$document")" ]]; then
        # Start the helper pod again, so that it mounts the merged state directories
        start_project_helper "$name"
      fi
    fi
  done
  engine_dir="$files_engine"
  engine_apply "$left" "$right"
  engine_dir="$state_engine"
  engine_apply "$(project_state_endpoint "$left")" "$(project_state_endpoint "$right")"
  local hook_status=0
  run_sync_hooks "$left" "$name" "$definition" merge "$files_engine/changed-left" || hook_status=1
  run_sync_hooks "$right" "$name" "$definition" merge "$files_engine/changed-right" || hook_status=1
  [[ "$hook_status" -eq 0 ]] || die "the merge completed, but a sync hook failed"
  log "Merged project $name of $opt_left and $opt_right"
}

# ---------------------------------------------------------------------------
# handoff
# ---------------------------------------------------------------------------

# Print the checkout paths of a project definition, one per line
checkout_paths() {
  jq --raw-output '.checkouts // [] | .[] | .path' <<<"$1"
}

# Copy the project secret data of the source to the current side, or delete it if the source has none
write_project_secret() {
  local name="$1"
  local data="$2"
  if [[ "$data" == '{}' ]]; then
    kube delete secret "$(project_secret "$name")" --ignore-not-found >/dev/null
  else
    write_secret_data "$(project_secret "$name")" "$data" "$PROJECT_LABEL=$name"
  fi
}

# Restore the checkouts of a project on an endpoint from manifest records, and record the changed
# worktrees as "<checkout> US <worktree> RS" records
# Usage: restore_checkouts <endpoint> <definition> <manifests-file> <changed-file>
restore_checkouts() {
  local endpoint="$1"
  local definition="$2"
  local manifests="$3"
  local changed="$4"
  local restored="$work_dir/restored"
  call_with_lines endpoint_exec --stdin "$endpoint" restore "$(endpoint_root "$endpoint")" -- checkout_restore_args "$definition" \
    <"$manifests" >"$restored" || die "cannot restore the checkouts on $(endpoint_label "$endpoint")"
  : >"$changed"
  endpoint_worktrees "$endpoint" "$definition" >"$work_dir/restored-worktrees" \
    || die "cannot list the worktrees on $(endpoint_label "$endpoint")"
  local restored_worktree checkout worktree location
  while IFS= read -r -d "$RS" restored_worktree; do
    while IFS="$US" read -r -d "$RS" checkout worktree location; do
      if [[ "$worktree" == "$restored_worktree" ]] && ! tr "$RS" '\n' <"$changed" | grep -qxF "$checkout$US$worktree"; then
        printf '%s%s%s%s' "$checkout" "$US" "$worktree" "$RS" >>"$changed"
      fi
    done <"$work_dir/restored-worktrees"
  done <"$restored"
}

# Append the records of one changed-worktrees file to another, without duplicates
merge_changed_files() {
  local target="$1"
  local source="$2"
  local record
  while IFS= read -r -d "$RS" record; do
    if ! tr "$RS" '\n' <"$target" | grep -qxF "$record"; then
      printf '%s%s' "$record" "$RS" >>"$target"
    fi
  done <"$source"
}

# Snapshot of a project replica, set by read_project_source
source_document=""
source_files=""
source_state=""
source_definition=""
source_secret=""
source_ssh_identity=""
source_ssh_authorized_keys=""
source_size=""
source_endpoint=""

# Validate a project document and record it as the config of the source
# Usage: read_source_document <document> <label>
read_source_document() {
  source_document="$1"
  validate_project_document "$2" "$source_document"
  source_files="$(document_files_lines "$source_document")"
  source_state="$(document_state_json "$source_document")"
  source_definition="$(document_definition "$source_document")"
}

# Check a stopped project replica on the current side as the source of a handoff or a backup, and
# record its config, its secrets and its volume size
read_project_source() {
  local name="$1"
  local label="$2"
  require_project "$name"
  local document
  document="$(project_document "$name")"
  read_source_document "$document" "$name on $label"
  source_secret="$(secret_data "$(project_secret "$name")")"
  require_project_ssh_identity "$name"
  source_ssh_identity="$(secret_data "$(project_ssh_identity_secret "$name")")"
  source_ssh_authorized_keys="$(secret_data "$(project_ssh_authorized_keys_secret "$name")")"
  source_size="$(project_volume_size "$name")"
  [[ -n "$source_size" ]] || die "project $name has no volume on $label"
  open_stopped_project_endpoint "$name" source_endpoint
  report_checks_section "Checkouts (source, $label)" "$source_endpoint" "$source_definition" source source
}

record_source_manifests() {
  log "Recording the worktree state of the source"
  call_with_lines endpoint_exec "$source_endpoint" manifests "$(endpoint_root "$source_endpoint")" \
    -- checkout_url_args "$source_definition" >"$work_dir/manifests" || die "cannot record the worktree state of the source"
}

# Endpoint of the target replica, set by check_project_target if the target has a volume
target_endpoint=""

# Check the project replica on the current side as the target of a handoff or a restore of the
# source manifests in $work_dir/manifests
check_project_target() {
  local name="$1"
  target_endpoint=""
  project_exists "$name" || return 0
  local target_definition removed path
  target_definition="$(project_definition "$name")"
  removed="$(comm -13 <(checkout_paths "$source_definition" | sort) <(checkout_paths "$target_definition" | sort))"
  for path in $removed; do
    add_refusal checkout-removal "target: the source config has no checkout $path: its files become untracked files"
  done
  [[ -n "$(project_volume_size "$name")" ]] || return 0
  open_stopped_project_endpoint "$name" target_endpoint
  section_header "Checkouts (target, $(current_side))"
  local items
  items="$(report_restore_checks "$target_endpoint" "$source_definition" "$work_dir/manifests" target target
    report_external_worktrees "$target_endpoint" "$target_definition" target target)" || exit 1
  section_items "$items" "No issues"
}

# Make the project replica on the current side a copy of the source snapshot
# Usage: write_project_target <name> <source-files-endpoint> <source-state-endpoint> <trigger>
# The source files endpoint holds the untracked files of the source, and the source state endpoint
# holds its project state directories.
write_project_target() {
  local name="$1"
  local files_endpoint="$2"
  local state_endpoint="$3"
  local trigger="$4"
  log "Writing the config and the secrets of $name to $(current_side)"
  write_project_config "$name" "$source_document"
  write_project_secret "$name" "$source_secret"
  write_secret_data "$(project_ssh_identity_secret "$name")" "$source_ssh_identity" "$PROJECT_LABEL=$name"
  write_secret_data "$(project_ssh_authorized_keys_secret "$name")" "$source_ssh_authorized_keys" "$PROJECT_LABEL=$name"
  if [[ -z "$(project_volume_size "$name")" ]]; then
    log "Creating the volume of $name with $source_size"
    create_project_volume "$name" "$source_size"
  fi
  regenerate_project_deployment "$name"
  # Start the helper pod again, so that it uses the new config
  open_stopped_project_endpoint "$name" target_endpoint

  log "Restoring the checkouts on $(current_side)"
  restore_checkouts "$target_endpoint" "$source_definition" "$work_dir/manifests" "$work_dir/changed-target"

  local files_engine state_engine target_state_endpoint
  target_state_endpoint="$(project_state_endpoint "$target_endpoint")"
  call_with_lines engine_run handoff "$files_endpoint" "$target_endpoint" project "$source_files" \
    -- checkout_vcs_args "$source_definition"
  engine_print_plan
  files_engine="$engine_dir"
  engine_run handoff "$state_endpoint" "$target_state_endpoint" project-state "$source_state"
  engine_print_plan
  state_engine="$engine_dir"
  engine_print_total "$files_engine" "$state_engine"
  engine_dir="$files_engine"
  engine_apply_side right "$target_endpoint"
  merge_changed_files "$work_dir/changed-target" "$files_engine/changed-right"
  engine_dir="$state_engine"
  engine_apply_side right "$target_state_endpoint"
  run_sync_hooks "$target_endpoint" "$name" "$source_definition" "$trigger" "$work_dir/changed-target" \
    || die "the $trigger completed, but a sync hook failed"
}

cmd_project_handoff() {
  local name="$1"
  validate_project_name "$name"
  require_sides --from "$opt_from" --to "$opt_to"
  init_refusals
  ensure_work_dir

  select_side "$opt_from"
  read_project_source "$name" "$opt_from"
  record_source_manifests
  select_side "$opt_to"
  check_project_target "$name"
  check_refusals handoff

  if [[ "$opt_dry_run" == true ]]; then
    local planning_target="$target_endpoint" planning_state_target
    if [[ -z "$planning_target" ]]; then
      mkdir -p "$work_dir/empty-target" "$work_dir/empty-state"
      planning_target="$(local_endpoint "$work_dir/empty-target")"
      planning_state_target="$(local_endpoint "$work_dir/empty-state")"
    else
      planning_state_target="$(project_state_endpoint "$target_endpoint")"
    fi
    log "The handoff restores the checkouts first, so the file plan can change"
    local files_engine
    call_with_lines engine_run handoff "$source_endpoint" "$planning_target" project "$source_files" \
      -- checkout_vcs_args "$source_definition"
    engine_print_plan
    files_engine="$engine_dir"
    engine_run handoff "$(project_state_endpoint "$source_endpoint")" "$planning_state_target" project-state "$source_state"
    engine_print_plan
    engine_print_total "$files_engine" "$engine_dir"
    return 0
  fi

  write_project_target "$name" "$source_endpoint" "$(project_state_endpoint "$source_endpoint")" handoff
  log "Handed off project $name from $opt_from to $opt_to. Start it with:"
  log "  dev project start --project $name --context ${opt_to%%/*}$([[ "$opt_to" != */* ]] || echo " --namespace ${opt_to#*/}")"
}
