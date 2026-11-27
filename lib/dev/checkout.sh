# shellcheck shell=bash
# Project checkouts and sync hooks

# Print the arguments "<path> <vcs>" of each checkout of a project definition, one per line
checkout_vcs_args() {
  jq --raw-output '.checkouts // [] | .[] | .path, .vcs' <<<"$1"
}

# Print the arguments "<path> <vcs> <url>" of each checkout of a project definition, one per line
checkout_url_args() {
  jq --raw-output '.checkouts // [] | .[] | .path, .vcs, .url' <<<"$1"
}

# Print the arguments "<path> <vcs> <url> <options>" of each checkout of a project definition, one per
# line. <options> is the JSON options object of the adapter.
checkout_restore_args() {
  jq --raw-output '.checkouts // [] | .[] | .path, .vcs, .url, (.options // {} | tojson)' <<<"$1"
}

# Print the sync hook of a checkout of a project definition
checkout_hook() {
  jq --raw-output --arg path "$2" '.checkouts // [] | .[] | select(.path == $path) | .hooks.sync // empty' <<<"$1"
}

project_hook() {
  jq --raw-output '.hooks.sync // empty' <<<"$1"
}

# Run a function with the lines of a command output as arguments
# Usage: call_with_lines <function> <fixed-argument>... -- <command>...
call_with_lines() {
  local function="$1"
  shift
  local fixed=()
  while [[ "$1" != -- ]]; do
    fixed+=("$1")
    shift
  done
  shift
  local lines=() line
  while IFS= read -r line; do
    lines+=("$line")
  done < <("$@")
  "$function" ${fixed[@]+"${fixed[@]}"} ${lines[@]+"${lines[@]}"}
}

# Print the worktree records "<checkout> US <worktree> US inside|outside RS" of a project
endpoint_worktrees() {
  local endpoint="$1"
  local definition="$2"
  call_with_lines endpoint_exec "$endpoint" worktrees "$(endpoint_root "$endpoint")" -- checkout_vcs_args "$definition"
}

# Run the sync hooks of the changed worktrees of a project
# Usage: run_sync_hooks <endpoint> <project> <definition> <trigger> <worktrees-file>
# The worktrees file holds "<checkout> US <worktree> RS" records. The project hook runs if the
# file is not empty.
run_sync_hooks() {
  local endpoint="$1"
  local name="$2"
  local definition="$3"
  local trigger="$4"
  local worktrees_file="$5"
  [[ -s "$worktrees_file" ]] || return 0
  local args=() worktree_options="" checkout worktree hook
  while IFS="$US" read -r -d "$RS" checkout worktree; do
    [[ -n "$worktree" ]] || continue
    worktree_options+=" --worktree $worktree"
    hook="$(checkout_hook "$definition" "$checkout")"
    [[ -z "$hook" ]] || args+=("$worktree" "$hook")
  done <"$worktrees_file"
  if ! endpoint_exec "$endpoint" run-hooks "$(endpoint_root "$endpoint")" "$trigger" "$(project_hook "$definition")" \
    ${args[@]+"${args[@]}"}; then
    log "Error: a sync hook failed on $(endpoint_label "$endpoint"). Run it again with:"
    log "  dev project hook sync --project $name$worktree_options"
    return 1
  fi
}

# Print a project document with a changed checkout list
# Usage: edit_checkouts <document> <yq-expression>, with P, V, U and O in the environment
edit_checkouts() {
  yq "$2" <<<"$1"
}

# Print a project document with an added checkout. An empty options object is omitted.
# Usage: add_checkout <document> <path> <vcs> <url> <options>
add_checkout() {
  local checkout='{"path": strenv(P), "vcs": strenv(V), "url": strenv(U)}'
  if [[ "$(jq 'length' <<<"$5")" -gt 0 ]]; then
    checkout+=' + (strenv(O) | from_json | {"options": .} | ... style="")'
  fi
  P="$2" V="$3" U="$4" O="$5" edit_checkouts "$1" ".project.checkouts = ((.project.checkouts // []) + [$checkout])"
}

require_no_checkout() {
  local definition="$1"
  local path="$2"
  [[ -z "$(jq --arg path "$path" '.checkouts // [] | .[] | select(.path == $path)' <<<"$definition")" ]] \
    || die "the project already has a checkout at $path"
}

require_checkout() {
  local definition="$1"
  local path="$2"
  [[ -n "$(jq --arg path "$path" '.checkouts // [] | .[] | select(.path == $path)' <<<"$definition")" ]] \
    || die "the project has no checkout at $path"
}

# Exit with an error if a project document with a changed checkout list is not valid
require_valid_checkouts() {
  local errors
  errors="$(project_document_errors "$1")"
  [[ -z "$errors" ]] || die "invalid checkout: $(printf '%s' "$errors" | tr '\n' ' ')"
}

# Validate a project document with a changed checkout list and store it
store_project_document() {
  require_valid_checkouts "$2"
  write_project_config "$1" "$2"
}

cmd_checkout_add() {
  local name="$1"
  local path="$2"
  require_project "$name"
  [[ -n "$opt_vcs" && -n "$opt_url" ]] || die "checkout add requires --vcs and --url"
  local options="${opt_options:-"{}"}"
  [[ "$(jq --raw-output 'type' <<<"$options" 2>/dev/null)" == object ]] || die "--options: expected a JSON object"
  options="$(jq --compact-output . <<<"$options")"
  local definition document
  definition="$(project_definition "$name")"
  require_no_checkout "$definition" "$path"
  document="$(project_document "$name")"
  document="$(add_checkout "$document" "$path" "$opt_vcs" "$opt_url" "$options")"
  require_valid_checkouts "$document"

  local endpoint root state
  open_project_endpoint "$name" endpoint
  root="$(endpoint_root "$endpoint")"
  if [[ "$path" == . ]]; then
    [[ "$opt_overwrite" == false ]] || die "--overwrite does not apply to a checkout at \".\" (the project root)"
    if endpoint_exec "$endpoint" detect "$root" . | grep -qxF "$opt_vcs"; then
      die "the project root is already a $opt_vcs repository: use \"dev project checkout adopt --project $name --path .\" instead"
    fi
  else
    state="$(endpoint_exec "$endpoint" path-state "$root" "$path")"
    if [[ "$state" == nonempty ]]; then
      [[ "$opt_overwrite" == true ]] || die "$path exists and is not empty: use --overwrite to replace it"
      log "Deleting $path"
      endpoint_exec "$endpoint" remove "$root" "$path"
    fi
  fi
  log "Cloning $opt_url into $path"
  endpoint_exec "$endpoint" clone "$root" "$path" "$opt_vcs" "$opt_url" "$options" || die "cannot clone $opt_url into $path"
  store_project_document "$name" "$document"
  log "Added checkout $path to $name"

  ensure_work_dir
  printf '%s%s%s%s' "$path" "$US" "$path" "$RS" >"$work_dir/changed"
  definition="$(project_definition "$name")"
  if [[ -n "$(checkout_hook "$definition" "$path")" ]]; then
    jq '.hooks = {}' <<<"$definition" >"$work_dir/definition"
    run_sync_hooks "$endpoint" "$name" "$(cat "$work_dir/definition")" add "$work_dir/changed"
  fi
}

cmd_checkout_adopt() {
  local name="$1"
  local path="$2"
  require_project "$name"
  local definition
  definition="$(project_definition "$name")"
  require_no_checkout "$definition" "$path"
  local endpoint root
  open_project_endpoint "$name" endpoint
  root="$(endpoint_root "$endpoint")"
  [[ "$(endpoint_exec "$endpoint" path-state "$root" "$path")" == nonempty ]] || die "$path does not exist or is empty"

  local detected vcs="$opt_vcs"
  detected="$(endpoint_exec "$endpoint" detect "$root" "$path")"
  if [[ -n "$vcs" ]]; then
    printf '%s\n' "$detected" | grep -qxF "$vcs" || die "$path is not a $vcs repository"
  else
    case "$(printf '%s\n' "$detected" | grep -c .)" in
      0) die "no VCS adapter detects $path" ;;
      1) vcs="$detected" ;;
      *) die "$path matches several VCS adapters ($(echo "$detected" | xargs)): select one with --vcs" ;;
    esac
  fi

  local remotes url="$opt_url"
  remotes="$(endpoint_exec "$endpoint" adapter "$vcs" remotes "$root/$path")"
  if [[ -n "$url" ]]; then
    printf '%s\n' "$remotes" | grep -qxF "$url" || die "$path has no remote with the URL $url"
  else
    case "$(printf '%s\n' "$remotes" | grep -c .)" in
      0) die "$path has no remotes" ;;
      1) url="$remotes" ;;
      *) die "$path has several remotes: select one with --url (one of: $(echo "$remotes" | xargs))" ;;
    esac
  fi

  local options
  options="$(endpoint_exec "$endpoint" adapter "$vcs" options "$root/$path" "$url")" \
    || die "cannot read the options of $path"
  local document
  document="$(project_document "$name")"
  document="$(add_checkout "$document" "$path" "$vcs" "$url" "$options")"
  store_project_document "$name" "$document"
  log "Adopted $path as a $vcs checkout of $name with the remote $url"
  [[ "$(jq 'length' <<<"$options")" -eq 0 ]] || log "Options from the repository config: $options"
}

cmd_checkout_remove() {
  local name="$1"
  local path="$2"
  require_project "$name"
  local definition
  definition="$(project_definition "$name")"
  require_checkout "$definition" "$path"
  local document
  document="$(project_document "$name")"
  document="$(P="$path" edit_checkouts "$document" 'del(.project.checkouts[] | select(.path == strenv(P)))')"
  if [[ "$opt_keep_files" == false ]]; then
    local endpoint
    open_project_endpoint "$name" endpoint
    if [[ "$path" == . ]]; then
      log "Deleting the tracked files and the repository data of the project root"
      endpoint_exec "$endpoint" remove-root-checkout "$(endpoint_root "$endpoint")" \
        "$(jq --raw-output '.checkouts[] | select(.path == ".") | .vcs' <<<"$definition")" \
        || die "cannot remove the checkout at the project root"
    else
      log "Deleting $path"
      endpoint_exec "$endpoint" remove "$(endpoint_root "$endpoint")" "$path"
    fi
  fi
  store_project_document "$name" "$document"
  log "Removed checkout $path from $name"
}

# Print the body of the manifest in a "<checkout> US <manifest> RS" record file, indented
print_manifest_body() {
  local record
  IFS= read -r -d "$RS" record <"$1" || true
  printf '%s\n' "${record#*"$US"}" | tail -n +2 | tr '\t' ' '
}

cmd_checkout_sync() {
  local name="$1"
  local path="$2"
  require_project "$name"
  local definition checkout_definition
  definition="$(project_definition "$name")"
  require_checkout "$definition" "$path"
  checkout_definition="$(jq --arg path "$path" '{checkouts: [.checkouts[] | select(.path == $path)]}' <<<"$definition")"
  local vcs url options
  {
    IFS= read -r _
    IFS= read -r vcs
    IFS= read -r url
    IFS= read -r options
  } < <(checkout_restore_args "$checkout_definition")

  init_refusals
  ensure_work_dir
  local endpoint root label
  open_project_endpoint "$name" endpoint
  root="$(endpoint_root "$endpoint")"
  label="$(current_side)"
  : >"$work_dir/changed"
  local detected=""
  if [[ "$(endpoint_exec "$endpoint" path-state "$root" "$path")" == nonempty ]]; then
    detected="$(endpoint_exec "$endpoint" detect "$root" "$path")"
  fi
  if ! grep -qxF "$vcs" <<<"$detected"; then
    if [[ "$opt_dry_run" == true ]]; then
      echo "$path is not a $vcs repository: a sync clones it"
      return 0
    fi
    endpoint_exec "$endpoint" ensure-checkout "$root" "$path" "$vcs" "$url" "$options" >"$work_dir/cloned" \
      || die "cannot clone $path. If the vcs of the checkout changed, convert the repository (e.g. with" \
        "\"jj git init --colocate\"), or remove the checkout and add it again"
    [[ ! -s "$work_dir/cloned" ]] || printf '%s%s%s%s' "$path" "$US" "$path" "$RS" >>"$work_dir/changed"
  fi
  local remotes
  remotes="$(endpoint_exec "$endpoint" adapter "$vcs" remotes "$root/$path")" || die "cannot read the remotes of $path"
  grep -qxF "$url" <<<"$remotes" \
    || die "$path has no remote with the URL $url. Point a remote at the URL (\"git remote set-url\" or" \
      "\"jj git remote set-url\"), or remove the checkout and add it again"

  section_header Target
  with_indented_stderr endpoint_exec "$endpoint" remote-manifest "$root" "$path" "$vcs" "$url" "$options" >"$work_dir/manifests" \
    || die "cannot read the target of $path from the remote"
  section_items "$(print_manifest_body "$work_dir/manifests")"
  section_header Checks
  local items
  items="$(report_restore_checks "$endpoint" "$checkout_definition" "$work_dir/manifests" "$label" sync)" || exit 1
  section_items "$items" "No issues"
  check_refusals "sync of $path"
  [[ "$opt_dry_run" == false ]] || return 0

  restore_checkouts "$endpoint" "$checkout_definition" "$work_dir/manifests" "$work_dir/changed-restore"
  merge_changed_files "$work_dir/changed" "$work_dir/changed-restore"
  run_sync_hooks "$endpoint" "$name" "$definition" sync "$work_dir/changed" \
    || die "the sync completed, but a sync hook failed"
  log "Synced checkout $path of $name"
}

cmd_checkout_list() {
  local name="$1"
  require_project "$name"
  local checkouts
  checkouts="$(definition_checkouts "$(project_definition "$name")")"
  if [[ -z "$checkouts" ]]; then
    log "Project $name has no checkouts"
    return
  fi
  { printf 'PATH\tVCS\tURL\n'; printf '%s\n' "$checkouts"; } | column -t -s $'\t'
}

cmd_project_hook() {
  local hook="$1"
  local name="$2"
  shift 2
  case "$hook" in
    sync) ;;
    startup|shutdown)
      [[ $# -eq 0 ]] || die "the $hook hook does not accept --worktree"
      run_lifecycle_hook "$name" "$hook"
      return
      ;;
    *) die "unknown hook: $hook (expected sync, startup or shutdown)" ;;
  esac
  require_project "$name"
  local definition endpoint
  definition="$(project_definition "$name")"
  open_project_endpoint "$name" endpoint
  ensure_work_dir
  : >"$work_dir/changed"
  endpoint_worktrees "$endpoint" "$definition" >"$work_dir/worktrees" \
    || die "cannot list the worktrees on $(endpoint_label "$endpoint")"
  local checkout worktree location found=" "
  while IFS="$US" read -r -d "$RS" checkout worktree location; do
    [[ "$location" == inside ]] || continue
    if [[ $# -gt 0 && " $* " != *" $worktree "* ]]; then
      continue
    fi
    found+="$worktree "
    printf '%s%s%s%s' "$checkout" "$US" "$worktree" "$RS" >>"$work_dir/changed"
  done <"$work_dir/worktrees"
  for worktree in "$@"; do
    [[ "$found" == *" $worktree "* ]] || die "$worktree is not a worktree of $name"
  done
  if [[ ! -s "$work_dir/changed" ]]; then
    printf '%s' "$RS" >"$work_dir/changed"
  fi
  run_sync_hooks "$endpoint" "$name" "$definition" manual "$work_dir/changed"
}

# Run the startup or shutdown hook of a project in its running container
# Usage: run_lifecycle_hook <project> <startup|shutdown>
run_lifecycle_hook() {
  local name="$1"
  local hook="$2"
  require_project "$name"
  if [[ -z "$(jq --raw-output --arg hook "$hook" '.hooks[$hook] // empty' <<<"$(project_definition "$name")")" ]]; then
    log "Project $name has no $hook hook"
    return
  fi
  require_running_project "$name"
  kube exec "deployment/$(project_resource "$name")" --container dev -- \
    "$IMAGE_DOTFILES_PATH/container/hook" "$hook" manual || die "the $hook hook failed"
}
