# shellcheck shell=bash
# Project sync: status, diff, merge and handoff

# Refusals of the current command, as "<kind> US <detail> RS" records
refusals_file=""

init_refusals() {
  ensure_work_dir
  refusals_file="$work_dir/refusals"
  : >"$refusals_file"
}

# Record a refusal, unless --allow names its kind
# Usage: add_refusal <kind> <detail> [allowable]
add_refusal() {
  local kind="$1"
  local detail="$2"
  local allowable="${3:-allowable}"
  if [[ "$allowable" == allowable ]] && list_contains "$opt_allow" "$kind"; then
    warn "allowed ($kind): $detail"
    return
  fi
  printf '%s%s%s%s' "$kind" "$US" "$detail" "$RS" >>"$refusals_file"
}

# Print the refusals and exit with an error if there are any
# Usage: check_refusals <operation> [allowable]
check_refusals() {
  local operation="$1"
  local allowable="${2:-allowable}"
  [[ -s "$refusals_file" ]] || return 0
  echo "refused"
  local kind detail kinds=""
  while IFS="$US" read -r -d "$RS" kind detail; do
    printf '  %-20s %s\n' "$kind" "$detail"
    list_contains "$kinds" "$kind" || kinds="${kinds:+$kinds,}$kind"
  done <"$refusals_file"
  if [[ "$allowable" == allowable ]]; then
    die "the $operation refuses. Fix the findings, or override them with --allow $kinds"
  fi
  die "the $operation refuses"
}

# Run the adapter checks of a project replica, and print the findings
# Usage: report_checks <endpoint> <definition> <label> <refusal-mode>
# <refusal-mode> is "source" (refusals of the finding kinds), "target" (refusals of kind
# target-loss) or "report" (no refusals).
report_checks() {
  local endpoint="$1"
  local definition="$2"
  local label="$3"
  local mode="$4"
  local checks
  checks="$(call_with_lines endpoint_exec "$endpoint" checks "$(endpoint_root "$endpoint")" -- checkout_url_args "$definition")" \
    || die "cannot check the checkouts of $label"
  local checkout kind severity detail
  while IFS="$US" read -r -d "$RS" checkout kind severity detail; do
    printf '  %-12s %-10s %-8s %s\n' "$checkout" "$kind" "$severity" "$detail"
    [[ "$severity" == refuse ]] || continue
    case "$mode" in
      source) add_refusal "$kind" "$label: $checkout: $detail" ;;
      target) add_refusal target-loss "$label: $checkout: $kind: $detail" ;;
    esac
  done < <(printf '%s' "$checks")
}

# Report the workspaces outside the project root
report_external_workspaces() {
  local endpoint="$1"
  local definition="$2"
  local label="$3"
  local mode="$4"
  local checkout workspace location
  while IFS="$US" read -r -d "$RS" checkout workspace location; do
    [[ "$location" == outside ]] || continue
    printf '  %-12s %s is outside the project root\n' "$checkout" "$workspace"
    [[ "$mode" == report ]] || add_refusal external-workspace "$label: $checkout: workspace $workspace is outside the project root"
  done < <(endpoint_workspaces "$endpoint" "$definition")
}

# ---------------------------------------------------------------------------
# status
# ---------------------------------------------------------------------------

cmd_project_status() {
  local name="$1"
  [[ -z "$opt_side" ]] || select_side "$opt_side"
  require_project "$name"
  init_refusals
  local label definition files endpoint
  label="$(current_side)"
  definition="$(project_definition "$name")"
  files="$(project_config_key "$name" files)"
  if project_running "$name"; then
    echo "container: running (a handoff requires a stopped container)"
  else
    echo "container: stopped"
  fi
  open_project_endpoint "$name" endpoint
  echo "checkouts"
  report_checks "$endpoint" "$definition" "$label" source
  report_external_workspaces "$endpoint" "$definition" "$label" source

  engine_init
  call_with_lines endpoint_exec "$endpoint" scan-project "$(endpoint_root "$endpoint")" -- checkout_vcs_args "$definition" \
    >"$engine_dir/left.scan" || die "cannot scan $label"
  : >"$engine_dir/right.scan"
  engine_join_scans "$engine_dir/left.scan" "$engine_dir/right.scan" >"$engine_dir/differences"
  engine_resolve_project_rules "$engine_dir/differences" "$files" >"$engine_dir/resolved"
  engine_join_rules "$engine_dir/resolved" "$engine_dir/differences" \
    | LC_ALL=C awk -v RS="$RS" -v FS="$US" '$2 == "none" { printf "%s%s%s%s%s%s-%s", $1, FS, $4, FS, $5, FS, RS }' \
    >"$engine_dir/unmatched"
  if [[ -s "$engine_dir/unmatched" ]]; then
    echo "untracked files that match no rule (not synced)"
    engine_print_unmatched single-side
  fi
  if [[ -s "$refusals_file" ]]; then
    check_refusals "handoff from $label"
  fi
  echo "A handoff from $label is possible"
}

# ---------------------------------------------------------------------------
# diff and merge
# ---------------------------------------------------------------------------

# Resolve one key of the project config of two replicas
# Prints the resolved text, or records a refusal and prints nothing.
# Usage: resolve_control_object <key> <left-text> <right-text> <strategy> <flag> <validator>
resolve_control_object() {
  local key="$1"
  local left="$2"
  local right="$3"
  local strategy="$4"
  local flag="$5"
  local validator="$6"
  if [[ "$left" == "$right" ]]; then
    printf '%s' "$left"
    return
  fi
  if [[ -z "$strategy" ]]; then
    {
      echo "config: $key differs:"
      diff -u --label "left/$key" --label "right/$key" <(printf '%s\n' "$left") <(printf '%s\n' "$right") | sed 's/^/  /' || true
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

# Select a side, check that a project exists, and print its config data
side_project_config() {
  local side="$1"
  local name="$2"
  select_side "$side"
  require_project "$name"
  project_config_data "$name"
}

# Usage: cmd_project_merge <name> diff|merge
cmd_project_merge() {
  local name="$1"
  local mode="$2"
  validate_project_name "$name"
  require_sides --left "$opt_left" --right "$opt_right"
  init_refusals
  local left_data right_data
  left_data="$(side_project_config "$opt_left" "$name")"
  right_data="$(side_project_config "$opt_right" "$name")"

  local project_yaml files
  echo "config"
  project_yaml="$(resolve_control_object project.yaml \
    "$(jq --raw-output '."project.yaml"' <<<"$left_data")" "$(jq --raw-output '."project.yaml"' <<<"$right_data")" \
    "$opt_config_strategy" --config-strategy project_yaml_errors)"
  files="$(resolve_control_object files \
    "$(jq --raw-output '.files' <<<"$left_data")" "$(jq --raw-output '.files' <<<"$right_data")" \
    "$opt_files_strategy" --files-strategy files_rules_errors)"
  if [[ -s "$refusals_file" ]]; then
    check_refusals "project $mode" not-allowable
  fi
  echo "  project.yaml and files resolved"
  local definition
  definition="$(printf '%s\n' "$project_yaml" | yaml_to_json)"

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

  echo "checkouts of the left side ($opt_left)"
  report_checks "$left" "$definition" left report
  echo "checkouts of the right side ($opt_right)"
  report_checks "$right" "$definition" right report

  call_with_lines engine_run merge "$left" "$right" project "$files" -- checkout_vcs_args "$definition"
  engine_print_plan merge
  [[ "$engine_refused" == false ]] || die "the project $mode refuses"
  [[ "$mode" == merge ]] || return 0

  local side
  for side in "$opt_left" "$opt_right"; do
    select_side "$side"
    if [[ "$(project_config_key "$name" project.yaml)" != "$project_yaml" || "$(project_config_key "$name" files)" != "$files" ]]; then
      log "Writing the merged config of $name to $side"
      write_project_config "$name" "$project_yaml" "$files"
      regenerate_project_deployment "$name"
    fi
  done
  engine_apply "$left" "$right"
  local hook_status=0
  run_sync_hooks "$left" "$name" "$definition" merge "$engine_dir/changed-left" || hook_status=1
  run_sync_hooks "$right" "$name" "$definition" merge "$engine_dir/changed-right" || hook_status=1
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
# workspaces as "<checkout> US <workspace> RS" records
# Usage: restore_checkouts <endpoint> <definition> <manifests-file> <changed-file>
restore_checkouts() {
  local endpoint="$1"
  local definition="$2"
  local manifests="$3"
  local changed="$4"
  local restored="$work_dir/restored"
  call_with_lines endpoint_exec --stdin "$endpoint" restore "$(endpoint_root "$endpoint")" -- checkout_url_args "$definition" \
    <"$manifests" >"$restored" || die "cannot restore the checkouts on $(endpoint_label "$endpoint")"
  : >"$changed"
  local restored_workspace checkout workspace location
  while IFS= read -r -d "$RS" restored_workspace; do
    while IFS="$US" read -r -d "$RS" checkout workspace location; do
      if [[ "$workspace" == "$restored_workspace" ]]; then
        printf '%s%s%s%s' "$checkout" "$US" "$workspace" "$RS" >>"$changed"
      fi
    done < <(endpoint_workspaces "$endpoint" "$definition")
  done <"$restored"
}

# Append the records of one changed-workspaces file to another, without duplicates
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

cmd_project_handoff() {
  local name="$1"
  validate_project_name "$name"
  require_sides --from "$opt_from" --to "$opt_to"
  init_refusals
  ensure_work_dir

  # Source preflight
  select_side "$opt_from"
  require_project "$name"
  local source_data definition files source_secret source_size source
  source_data="$(project_config_data "$name")"
  definition="$(project_definition "$name")"
  files="$(project_config_key "$name" files)"
  validate_project_config "$name on $opt_from" "$(jq --raw-output '."project.yaml"' <<<"$source_data")" "$files"
  source_secret="$(secret_data "$(project_secret "$name")")"
  source_size="$(project_volume_size "$name")"
  [[ -n "$source_size" ]] || die "project $name has no volume on $opt_from"
  open_stopped_project_endpoint "$name" source
  echo "source checkouts"
  report_checks "$source" "$definition" "source" source
  report_external_workspaces "$source" "$definition" "source" source

  # Target preflight
  select_side "$opt_to"
  local target=""
  if project_exists "$name"; then
    local target_definition removed
    target_definition="$(project_definition "$name")"
    removed="$(comm -13 <(checkout_paths "$definition" | sort) <(checkout_paths "$target_definition" | sort))"
    local path
    for path in $removed; do
      add_refusal checkout-removal "target: the source config has no checkout $path: its files become untracked files"
    done
    if [[ -n "$(project_volume_size "$name")" ]]; then
      open_stopped_project_endpoint "$name" target
      echo "target checkouts"
      report_checks "$target" "$target_definition" "target" target
      report_external_workspaces "$target" "$target_definition" "target" target
    fi
  fi
  check_refusals handoff

  log "Recording the workspace state of the source"
  call_with_lines endpoint_exec "$source" manifests "$(endpoint_root "$source")" -- checkout_url_args "$definition" \
    >"$work_dir/manifests" || die "cannot record the workspace state of the source"

  if [[ "$opt_dry_run" == true ]]; then
    local planning_target="$target"
    if [[ -z "$planning_target" ]]; then
      mkdir -p "$work_dir/empty-target"
      planning_target="$(local_endpoint "$work_dir/empty-target")"
    fi
    echo "plan (the checkouts are restored first, so the file plan can change)"
    call_with_lines engine_run handoff "$source" "$planning_target" project "$files" -- checkout_vcs_args "$definition"
    engine_print_plan handoff
    return 0
  fi

  # Target changes
  ensure_namespace
  log "Writing the config and the secret of $name to $opt_to"
  write_project_config "$name" "$(jq --raw-output '."project.yaml"' <<<"$source_data")" "$files"
  write_project_secret "$name" "$source_secret"
  if [[ -z "$(project_volume_size "$name")" ]]; then
    log "Creating the volume of $name with $source_size"
    create_project_volume "$name" "$source_size"
  fi
  regenerate_project_deployment "$name"
  # Start the helper pod again, so that it uses the new config
  open_stopped_project_endpoint "$name" target

  log "Restoring the checkouts on $opt_to"
  restore_checkouts "$target" "$definition" "$work_dir/manifests" "$work_dir/changed-target"

  call_with_lines engine_run handoff "$source" "$target" project "$files" -- checkout_vcs_args "$definition"
  engine_print_plan handoff
  engine_apply "$source" "$target"
  merge_changed_files "$work_dir/changed-target" "$engine_dir/changed-right"
  run_sync_hooks "$target" "$name" "$definition" handoff "$work_dir/changed-target" \
    || die "the handoff completed, but a sync hook failed"
  log "Handed off project $name from $opt_from to $opt_to. Start it with:"
  log "  dev project start $name --context ${opt_to%%/*}$([[ "$opt_to" != */* ]] || echo " --namespace ${opt_to#*/}")"
}
