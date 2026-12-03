# shellcheck shell=bash
# Environment variable secrets

# Write the data of the managed secret
write_env_secret() {
  if [[ -n "$opt_project" ]]; then
    write_secret_data "$opt_secret" "$1" "$PROJECT_LABEL=$opt_project"
  else
    write_secret_data "$opt_secret" "$1"
  fi
}

# Annotate the running project pods that mount the managed secret, so that the kubelet refreshes its
# files within seconds instead of within about a minute
# Sets env_refresh_note to the suffix of the log line of the change, env_refreshed to true if a pod was
# refreshed, and env_refresh_failed to true if the annotation failed.
refresh_env_secret() {
  env_refresh_note=""
  env_refreshed=false
  env_refresh_failed=false
  local mounted
  mounted="$(kube get deployments --selector "$PROJECT_LABEL" --output json 2>/dev/null \
    | jq --raw-output --arg secret "$opt_secret" \
      '[.items[] | select(any(.spec.template.spec.volumes[]?; .secret.secretName? == $secret))] | length > 0')"
  if [[ "$mounted" != true ]]; then
    env_refresh_note=" (not mounted)"
    return
  fi
  local pods
  pods="$(kube get pods --selector "$PROJECT_LABEL" --output json 2>/dev/null \
    | jq --raw-output --arg secret "$opt_secret" --arg label "$PROJECT_LABEL" '
      .items[]
      | select(.status.phase == "Running")
      | select(any(.spec.volumes[]?; .secret.secretName? == $secret))
      | [.metadata.name, .metadata.labels[$label]]
      | @tsv')"
  [[ -n "$pods" ]] || return 0
  local names=() projects=() name project
  while IFS=$'\t' read -r name project; do
    names+=("$name")
    [[ " ${projects[*]-} " == *" $project "* ]] || projects+=("$project")
  done <<<"$pods"
  if ! kube annotate pods "${names[@]}" --overwrite \
    "$ENV_UPDATED_ANNOTATION=$(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null 2>&1; then
    env_refresh_failed=true
    return
  fi
  env_refreshed=true
  local list
  list="$(printf '%s, ' "${projects[@]}")"
  env_refresh_note=" (refreshed: ${list%, })"
}

# Log the result of refresh_env_secret, after the log line of the change
log_env_refresh_result() {
  if [[ "$env_refresh_failed" == true ]]; then
    log "Warning: could not refresh the project containers: new shells get the change within about a minute"
  elif [[ "$env_refreshed" == true ]]; then
    log "Running shell processes retain their existing values"
  fi
}

# Print the keys of a secret
print_secret_keys() {
  local secret="$1"
  local note="${2:-}"
  if ! resource_exists secret "$secret"; then
    echo "$secret$note: (secret does not exist)"
    return
  fi
  local keys
  keys="$(secret_data "$secret" | jq --raw-output 'keys[]')"
  if [[ -z "$keys" ]]; then
    echo "$secret$note: (no keys)"
  else
    echo "$secret$note ($(printf '%s\n' "$keys" | grep -c .) keys):"
    printf '%s\n' "$keys" | sed 's/^/  /'
  fi
}

cmd_env_list() {
  local secrets secret
  if [[ -n "$opt_project" ]]; then
    secrets="$(project_env_secrets "$opt_project")"
  else
    secrets="$(printf '%s\n' "$DEFAULT_ENV_SECRET" $(mounted_env_secrets))"
  fi
  for secret in $secrets; do
    print_secret_keys "$secret"
  done
  if ! printf '%s\n' "$secrets" | grep -qxF "$opt_secret"; then
    print_secret_keys "$opt_secret" " (not mounted)"
  fi
}

cmd_env_get() {
  local key="$1"
  local value
  value="$(secret_data "$opt_secret" | jq --raw-output --arg key "$key" '.[$key] // empty')"
  [[ -n "$value" ]] || die "$opt_secret has no key $key"
  printf '%s' "$value" | base64 --decode
}

cmd_env_set() {
  local key="$1"
  is_valid_env_name "$key" || die "invalid environment variable name: $key"
  local value
  if [[ -t 0 ]]; then
    read -r -s -p "Value for $key: " value
    echo >&2
  else
    value="$(cat)"
  fi
  local data
  data="$(secret_data "$opt_secret" | ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED')"
  write_env_secret "$data"
  refresh_env_secret
  log "Set $key in $opt_secret$env_refresh_note"
  log_env_refresh_result
}

cmd_env_unset() {
  local data key
  data="$(secret_data "$opt_secret")"
  for key in "$@"; do
    data="$(jq --arg key "$key" 'del(.[$key])' <<<"$data")"
  done
  write_env_secret "$data"
  refresh_env_secret
  log "Removed $* from $opt_secret$env_refresh_note"
  log_env_refresh_result
}

# Parse one line of a .env file into env_line_name and env_line_value
# dev reads a subset of the .env format of the dotfiles, in which $HOME is the only expansion:
# - 'value' keeps everything between the quotes as written.
# - "value" turns \$ \\ \" \` into the escaped character and \n into a newline. Other backslashes stay.
# - An unquoted value cannot contain a backslash.
# - In unquoted and double-quoted values, $HOME and ${HOME} become env_home_dir. Any other $ is refused.
# Return 0 for an entry, 1 for a blank or comment line, and 2 for a refused line, with the reason in
# env_line_error.
parse_env_line() {
  local line="$1"
  [[ -n "${line//[[:space:]]/}" && "$line" != \#* ]] || return 1
  if [[ "$line" != *=* ]]; then
    env_line_error="expected NAME=value, found: $line"
    return 2
  fi
  env_line_name="${line%%=*}"
  local value="${line#*=}"
  if ! is_valid_env_name "$env_line_name"; then
    env_line_error="invalid environment variable name: $env_line_name"
    return 2
  fi
  if [[ ${#value} -ge 2 && "$value" == \'*\' ]]; then
    env_line_value="${value:1:${#value}-2}"
    return 0
  fi
  if [[ ${#value} -ge 2 && "$value" == \"*\" ]]; then
    parse_env_value double "${value:1:${#value}-2}" || return 2
    return 0
  fi
  parse_env_value unquoted "$value" || return 2
}

# Set env_line_value to the value of an unquoted value or of the text between double quotes, or set
# env_line_error and return 1
# Usage: parse_env_value <unquoted|double> <text>
# shellcheck disable=SC2016 # '$HOME' and '${HOME}' are the literal text to match
parse_env_value() {
  local mode="$1" text="$2"
  local result="" index=0 char next
  while [[ "$index" -lt "${#text}" ]]; do
    char="${text:index:1}"
    if [[ "$char" == '$' ]]; then
      if [[ "${text:index:7}" == '${HOME}' ]]; then
        result+="$env_home_dir"
        index=$((index + 7))
      elif [[ "${text:index:5}" == '$HOME' && ! "${text:index+5:1}" =~ [A-Za-z0-9_] ]]; then
        result+="$env_home_dir"
        index=$((index + 5))
      else
        env_line_error="$env_line_name: \$HOME and \${HOME} are the only expansions, use single quotes for a literal \$"
        return 1
      fi
      continue
    fi
    if [[ "$char" != "\\" ]]; then
      result+="$char"
      index=$((index + 1))
      continue
    fi
    if [[ "$mode" == unquoted ]]; then
      env_line_error="$env_line_name: an unquoted value cannot contain \\, use quotes"
      return 1
    fi
    next="${text:index+1:1}"
    case "$next" in
      '$'|"\\"|'"'|'`') result+="$next" ;;
      n) result+=$'\n' ;;
      '')
        env_line_error="$env_line_name: a double-quoted value cannot end with a backslash"
        return 1
        ;;
      *) result+="\\$next" ;;
    esac
    index=$((index + 2))
  done
  env_line_value="$result"
}

# Set env_home_dir to the home directory of the project containers, which $HOME becomes in imported values
set_env_home_dir() {
  [[ -n "$(setting username)" ]] || die "namespace $namespace has no username setting: run dev namespace setup"
  env_home_dir="$(user_home)"
}

# Print a value in double quotes, in the .env format, without expansions
format_env_value() {
  local value="$1"
  local result="" index char
  for ((index = 0; index < ${#value}; index++)); do
    char="${value:index:1}"
    case "$char" in
      "\\"|'"'|'$'|'`') result+="\\$char" ;;
      $'\n') result+='\n' ;;
      *) result+="$char" ;;
    esac
  done
  printf '"%s"' "$result"
}

# Print the NAME=value pairs of a .env file, one per NUL-terminated entry, and exit with an error at
# the first refused line
read_env_file() {
  local file="$1"
  local line number=0 status
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    status=0
    parse_env_line "$line" || status=$?
    case "$status" in
      0) printf '%s=%s\0' "$env_line_name" "$env_line_value" ;;
      1) ;;
      *) die "$file:$number: $env_line_error" ;;
    esac
  done <"$file"
}

cmd_env_import() {
  ensure_work_dir
  set_env_home_dir
  local data='{}'
  if [[ "$opt_replace" == false ]]; then
    data="$(secret_data "$opt_secret")"
  fi
  local seen=" " file entry key value
  for file in "$@"; do
    [[ -f "$file" ]] || die "file not found: $file"
    read_env_file "$file" >"$work_dir/entries"
    while IFS= read -r -d '' entry; do
      key="${entry%%=*}"
      value="${entry#*=}"
      [[ "$seen" != *" $key "* ]] || die "$key is set by more than one of the imported files"
      seen+="$key "
      data="$(ENCODED="$(printf '%s' "$value" | base64_encode)" jq --arg key "$key" '.[$key] = env.ENCODED' <<<"$data")"
    done <"$work_dir/entries"
  done
  write_env_secret "$data"
  local keys=($seen)
  refresh_env_secret
  log "Imported ${#keys[@]} values into $opt_secret$env_refresh_note:"
  for key in "${keys[@]}"; do
    log "  $key"
  done
  log_env_refresh_result
}

cmd_env_edit() {
  ensure_work_dir
  set_env_home_dir
  local data key value
  data="$(secret_data "$opt_secret")"
  touch "$work_dir/env"
  for key in $(jq --raw-output 'keys[]' <<<"$data"); do
    value="$(jq --raw-output --arg key "$key" '.[$key]' <<<"$data" | base64 --decode; printf x)"
    printf '%s=%s\n' "$key" "$(format_env_value "${value%x}")" >>"$work_dir/env"
  done
  "$DOTFILES_PATH/bin/edit" <"$work_dir/env" >"$work_dir/edited"
  local edited='{}' line number=0 status
  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    status=0
    parse_env_line "$line" || status=$?
    case "$status" in
      0)
        edited="$(ENCODED="$(printf '%s' "$env_line_value" | base64_encode)" \
          jq --arg key "$env_line_name" '.[$key] = env.ENCODED' <<<"$edited")"
        ;;
      1) ;;
      *) die "line $number: $env_line_error" ;;
    esac
  done <"$work_dir/edited"
  write_env_secret "$edited"
  refresh_env_secret
  log "Updated $opt_secret$env_refresh_note"
  log_env_refresh_result
}

cmd_env_mount() {
  local secret="$1"
  [[ "$secret" != "$DEFAULT_ENV_SECRET" ]] || die "$DEFAULT_ENV_SECRET is always mounted"
  if [[ " $(mounted_env_secrets) " == *" $secret "* ]]; then
    log "$secret is already mounted"
    return
  fi
  resource_exists secret "$secret" || log "Warning: secret $secret does not exist in namespace $namespace yet"
  set_setting env-secrets "$(echo "$(mounted_env_secrets) $secret" | xargs)"
  save_settings
  log "Mounted $secret at $ENV_MOUNT_DIR/$secret"
  regenerate_all_project_deployments
}

cmd_env_unmount() {
  local secret="$1"
  local remaining="" name
  for name in $(mounted_env_secrets); do
    [[ "$name" == "$secret" ]] || remaining+=" $name"
  done
  if [[ "$(echo "$remaining" | xargs)" == "$(mounted_env_secrets)" ]]; then
    log "$secret is not mounted"
    return
  fi
  set_setting env-secrets "$(echo "$remaining" | xargs)"
  save_settings
  log "Unmounted $secret"
  regenerate_all_project_deployments
}

# Check that exactly one --key is given
expect_one_key() {
  [[ ${#opt_keys[@]} -eq 1 ]] || usage_error "$command_key requires one --key <key>"
}

# Run an env action on the managed secret
# Usage: run_env_action <action> [<argument>...]
run_env_action() {
  local action="$1"
  shift
  case "$action" in
    list) expect_args 0 0; cmd_env_list ;;
    get) expect_args 0 0; expect_one_key; cmd_env_get "${opt_keys[0]}" ;;
    set) expect_args 0 0; expect_one_key; cmd_env_set "${opt_keys[0]}" ;;
    unset)
      expect_args 0 0
      [[ ${#opt_keys[@]} -gt 0 ]] || usage_error "$command_key requires --key <key>"
      cmd_env_unset "${opt_keys[@]}"
      ;;
    import) expect_args 1; cmd_env_import "$@" ;;
    edit) expect_args 0 0; cmd_env_edit ;;
    *) usage_error "Unknown command: $command_key" ;;
  esac
}

# Usage: cmd_namespace_env <action> [<argument>...]
cmd_namespace_env() {
  local action="$1"
  shift
  opt_secret="${opt_secret:-$DEFAULT_ENV_SECRET}"
  case "$action" in
    mount)
      expect_args 0 0; require_option "--existing-secret <name>" "$opt_existing_secret"
      cmd_env_mount "$opt_existing_secret"
      ;;
    unmount)
      expect_args 0 0; require_option "--existing-secret <name>" "$opt_existing_secret"
      cmd_env_unmount "$opt_existing_secret"
      ;;
    *) run_env_action "$action" "$@" ;;
  esac
}

# Usage: cmd_project_env <project> <action> [<argument>...]
cmd_project_env() {
  local name="$1"
  shift
  require_project "$name"
  opt_secret="$(project_secret "$name")"
  run_env_action "$@"
}

