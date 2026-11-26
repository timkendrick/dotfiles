# shellcheck shell=bash
# Project config, validation, lifecycle and container access

PROJECT_NAME_PATTERN='^[a-z0-9]([-a-z0-9]{0,28}[a-z0-9])?$'
STORAGE_SIZE_PATTERN='^[0-9]+(\.[0-9]+)?(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$'
# Prefix of the error lines that "project edit" adds to the editor contents
EDIT_ERROR_PREFIX="# dev error: "
DEFAULT_PROJECT_YAML="checkouts: []"

validate_project_name() {
  [[ "$1" =~ $PROJECT_NAME_PATTERN ]] \
    || die "invalid project name: $1 (use at most 30 lowercase letters, digits and '-', starting and ending with a letter or digit)"
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

project_exists() {
  resource_exists configmap "$(project_resource "$1")"
}

require_project() {
  validate_project_name "$1"
  project_exists "$1" || die "project $1 does not exist in namespace $namespace of $(resolve_context)"
}

# Print the data of the project ConfigMap as JSON: {"project.yaml": ..., "files": ...}
project_config_data() {
  kube get configmap "$(project_resource "$1")" --output json | jq '.data // {} | {"project.yaml": (."project.yaml" // ""), files: (.files // "")}'
}

# Print one key of the project ConfigMap
project_config_key() {
  project_config_data "$1" | jq --raw-output --arg key "$2" '.[$key]'
}

# Print a project.yaml document as JSON. An empty document is an empty object.
yaml_to_json() {
  local json
  json="$(yq --output-format=json '.' -)" || return 1
  if [[ -z "$json" || "$json" == null ]]; then
    echo '{}'
  else
    echo "$json"
  fi
}

# Print the project definition (project.yaml) of a project as JSON
project_definition() {
  project_config_key "$1" project.yaml | yaml_to_json || die "the project.yaml of $1 is not valid YAML"
}

# Write the project ConfigMap
write_project_config() {
  local name="$1"
  local project_yaml="$2"
  local files="$3"
  local newline=$'\n'
  [[ -z "$project_yaml" || "$project_yaml" == *"$newline" ]] || project_yaml+="$newline"
  [[ -z "$files" || "$files" == *"$newline" ]] || files+="$newline"
  jq --null-input \
    --arg name "$(project_resource "$name")" \
    --arg project_yaml "$project_yaml" \
    --arg files "$files" \
    --argjson labels "$(project_pod_labels "$name" config)" \
    '{
      apiVersion: "v1",
      kind: "ConfigMap",
      metadata: {name: $name, labels: $labels},
      data: {"project.yaml": $project_yaml, files: $files}
    }' | kube apply --filename - >/dev/null
}

# Print the names of the executables in a directory, one per line
executable_names() {
  local path
  for path in "$1"/*; do
    [[ -f "$path" && -x "$path" ]] && echo "${path##*/}"
  done
  return 0
}

# Print the errors of a project.yaml document, one per line
project_yaml_errors() {
  local text="$1"
  local json
  if ! json="$(printf '%s\n' "$text" | yaml_to_json 2>&1)"; then
    echo "invalid YAML: $(printf '%s' "$json" | tr '\n' ' ')"
    return
  fi
  local adapters
  adapters="$(executable_names "$ADAPTERS_PATH" | jq --raw-input --slurp 'split("\n") | map(select(. != ""))')"
  jq --raw-output --argjson adapters "$adapters" \
    '
    def check_hooks(where):
      if type != "object" then ["\(where): expected a mapping"]
      else
        [keys[] | select(. != "sync") | "\(where): unknown field: \(.)"]
        + (if has("sync") and (.sync | type) != "string" then ["\(where).sync: expected a string"] else [] end)
      end;
    def check_path(where):
      if type != "string" then ["\(where): expected a string"]
      elif . == "." then []
      elif . == "" or startswith("/") or endswith("/") or (split("/") | any(. == "" or . == "." or . == ".." or . == ".git" or . == ".jj"))
      then ["\(where): expected a relative path without empty, \".\", \"..\", \".git\" or \".jj\" components"]
      else [] end;
    def nested(a; b): (b | startswith(a + "/"));
    if type != "object" then ["the document must be a mapping"]
    else
      [keys[] | select(IN("env", "secrets", "hooks", "checkouts") | not) | "unknown field: \(.)"]
      + (if has("env") then
          if (.env | type) != "object" then ["env: expected a mapping"]
          else
            [.env | to_entries[] | select(.key | test("^[A-Za-z_][A-Za-z0-9_]*$") | not) | "env.\(.key): invalid env var name"]
            + [.env | to_entries[] | select(.value | type != "string") | "env.\(.key): expected a string"]
          end
        else [] end)
      + (if has("secrets") then
          if (.secrets | type) != "array" then ["secrets: expected a list"]
          else
            [.secrets | to_entries[] | select((.value | type) != "string" or (.value | test("^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$") | not))
              | "secrets[\(.key)]: expected a Secret name"]
          end
        else [] end)
      + (if has("hooks") then .hooks | check_hooks("hooks") else [] end)
      + (if has("checkouts") then
          if (.checkouts | type) != "array" then ["checkouts: expected a list"]
          else
            (.checkouts | to_entries | map(
              .key as $index | .value as $checkout | "checkouts[\($index)]" as $where
              | if ($checkout | type) != "object" then ["\($where): expected a mapping"]
                else
                  [$checkout | keys[] | select(IN("path", "vcs", "url", "hooks", "options") | not) | "\($where): unknown field: \(.)"]
                  + [("path", "vcs", "url") as $field | select($checkout | has($field) | not) | "\($where): missing field: \($field)"]
                  + (if $checkout | has("path") then $checkout.path | check_path("\($where).path") else [] end)
                  + (if ($checkout | has("vcs")) and (($checkout.vcs | type) != "string" or ($adapters | index($checkout.vcs) | not))
                     then ["\($where).vcs: expected one of: \($adapters | join(", "))"] else [] end)
                  + (if ($checkout | has("url")) and (($checkout.url | type) != "string" or $checkout.url == "")
                     then ["\($where).url: expected a non-empty string"] else [] end)
                  + (if $checkout | has("hooks") then $checkout.hooks | check_hooks("\($where).hooks") else [] end)
                  + (if ($checkout | has("options")) and ($checkout.options | type) != "object"
                     then ["\($where).options: expected a mapping"] else [] end)
                end
            ) | add // [])
            + ([.checkouts[] | objects | .path | strings] as $paths
              | if ($paths | index(".")) != null and (.checkouts | length) > 1
                then ["checkouts: a checkout at \".\" (the project root) must be the only checkout"] else [] end)
            + ([.checkouts[] | objects | .path | strings] as $paths
              | [range(0; $paths | length) as $i | range(0; $paths | length) as $j
                | select($i < $j)
                | $paths[$i] as $a | $paths[$j] as $b
                | if $a == $b then "checkouts: duplicate path: \($a)"
                  elif nested($a; $b) or nested($b; $a) then "checkouts: nested paths: \($a) and \($b)"
                  else empty end])
          end
        else [] end)
    end
    | .[]
    ' <<<"$json"
  local index vcs options
  while IFS=$'\t' read -r index vcs options; do
    "$ADAPTERS_PATH/$vcs" validate-options "$options" | sed "s/^/checkouts[$index].options: /"
  done < <(jq --raw-output --argjson adapters "$adapters" '
    if type == "object" and (.checkouts | type) == "array" then
      .checkouts | to_entries[]
      | select((.value | type) == "object" and (.value.options | type) == "object" and (.value.vcs as $vcs | $adapters | index($vcs)) != null)
      | [.key, .value.vcs, (.value.options | tojson)] | join("\t")
    else empty end
  ' <<<"$json")
}

# Print the errors of a files rule list, one per line
files_rules_errors() {
  local text="$1"
  local line_number=0 line pattern strategy extra
  while IFS= read -r line || [[ -n "$line" ]]; do
    line_number=$((line_number + 1))
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    read -r pattern strategy extra <<<"$line"
    if [[ -z "$strategy" || -n "$extra" ]]; then
      echo "line $line_number: expected \"<pattern> <strategy>\""
      continue
    fi
    [[ "$pattern" != !* ]] || echo "line $line_number: negated patterns are not supported: $pattern"
    [[ "$pattern" != / ]] || echo "line $line_number: invalid pattern: $pattern"
    [[ "$pattern" != *$RS* && "$pattern" != *$US* ]] || echo "line $line_number: invalid pattern"
    is_strategy "$strategy" || echo "line $line_number: unknown strategy: $strategy"
  done <<<"$text"
}

# Return 0 if a strategy exists in the local strategies directory
is_strategy() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+$ && -f "$STRATEGIES_PATH/$1" && -x "$STRATEGIES_PATH/$1" ]]
}

# Exit with an error if a project config is not valid
validate_project_config() {
  local label="$1"
  local project_yaml="$2"
  local files="$3"
  local errors
  errors="$(project_yaml_errors "$project_yaml"; files_rules_errors "$files" | sed 's/^/files: /')"
  [[ -z "$errors" ]] && return 0
  log "Error: invalid config of project $label:"
  printf '%s\n' "$errors" | sed 's/^/  /' >&2
  exit 1
}

# Print the checkouts of a project definition as lines of "<path><TAB><vcs><TAB><url>"
definition_checkouts() {
  jq --raw-output '.checkouts // [] | .[] | [.path, .vcs, .url] | join("\t")' <<<"$1"
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

cmd_project_create() {
  local name="$1"
  validate_project_name "$name"
  [[ -n "$opt_storage" ]] || die "project create requires --storage <size> (e.g. --storage 50Gi)"
  [[ "$opt_storage" =~ $STORAGE_SIZE_PATTERN ]] || die "invalid storage size: $opt_storage"
  ! project_exists "$name" || die "project $name already exists"

  local project_yaml="$DEFAULT_PROJECT_YAML" files=""
  if [[ -n "$opt_template" ]]; then
    local template_path="$opt_template" template_label="$opt_template"
    if [[ "$opt_template" == "-" ]]; then
      template_path="/dev/stdin"
      template_label="template from stdin"
    fi
    [[ -r "$template_path" ]] || die "template not found: $opt_template"
    local template
    template="$(cat "$template_path")" || die "failed to read template: $opt_template"
    local unknown
    unknown="$(yq '. // {} | keys | .[] | select(. != "project" and . != "files")' <<<"$template")" \
      || die "$template_label is not valid YAML"
    [[ -z "$unknown" ]] || die "$template_label: unknown fields: $(echo "$unknown" | xargs)"
    [[ "$(yq '.files | type' <<<"$template")" =~ ^\!\!(str|null)$ ]] || die "$template_label: files: expected a string"
    if [[ "$(yq '.project | type' <<<"$template")" != '!!null' ]]; then
      project_yaml="$(yq '.project' <<<"$template")"
    fi
    files="$(yq '.files // ""' <<<"$template")"
  fi
  validate_project_config "$name" "$project_yaml" "$files"
  local authorized_key_path="${opt_ssh_authorized_key:-$(default_ssh_public_key)}" authorized_key=""
  if [[ -n "$authorized_key_path" ]]; then
    authorized_key="$(read_public_key_file "$authorized_key_path")"
  fi

  ensure_namespace
  log "Creating project $name with a $opt_storage volume"
  create_project_volume "$name" "$opt_storage"
  write_project_config "$name" "$project_yaml" "$files"
  write_project_authorized_keys "$name" "$authorized_key"
  if [[ -n "$authorized_key" ]]; then
    log "Authorized $authorized_key_path for SSH logins"
  else
    warn "no SSH public key found in ~/.ssh: SSH logins fail until you run \"dev project ssh-authorized-key add --project $name <file>\""
  fi
  generate_project_ssh_identity "$name"
  log_new_ssh_identity "$name"
  checkout_sync_hints "$name" "$DEFAULT_PROJECT_YAML" "$project_yaml"
  log "Run \"dev project start --project $name\" to start the project container"
}

create_project_volume() {
  local name="$1"
  local size="$2"
  jq --null-input \
    --arg name "$(project_resource "$name")" \
    --arg size "$size" \
    --argjson labels "$(project_pod_labels "$name" project)" \
    '{
      apiVersion: "v1",
      kind: "PersistentVolumeClaim",
      metadata: {name: $name, labels: $labels},
      spec: {accessModes: ["ReadWriteOnce"], resources: {requests: {storage: $size}}}
    }' | kube apply --filename - >/dev/null
}

# Print the requested size of the project volume, or nothing if it does not exist
project_volume_size() {
  kube get persistentvolumeclaim "$(project_resource "$1")" --output 'jsonpath={.spec.resources.requests.storage}' 2>/dev/null || true
}

# Print the names of the projects, one per line
project_names() {
  kube get configmaps --selector "$PROJECT_LABEL" \
    --output "jsonpath={range .items[*]}{.metadata.labels.dev\.project}{\"\\n\"}{end}" | sort
}

cmd_project_list() {
  local names
  names="$(project_names)"
  if [[ -z "$names" ]]; then
    log "Namespace $namespace has no projects"
    return
  fi
  local name state size
  {
    printf 'NAME\tCONTAINER\tSTORAGE\n'
    for name in $names; do
      if project_running "$name"; then
        state=running
      else
        state=stopped
      fi
      size="$(project_volume_size "$name")"
      printf '%s\t%s\t%s\n' "$name" "$state" "${size:-(no volume)}"
    done
  } | column -t -s $'\t'
}

cmd_project_show() {
  local name="$1"
  require_project "$name"
  local data
  data="$(project_config_data "$name")"
  echo "# project.yaml"
  jq --join-output '."project.yaml"' <<<"$data"
  echo "# files"
  jq --join-output '.files' <<<"$data"
}

# Open text in the editor until it passes validation, and print the result
# Usage: edit_until_valid <validator> <text>
edit_until_valid() {
  local validator="$1"
  local text="$2"
  local errors=""
  while true; do
    if [[ -n "$errors" ]]; then
      text="$(printf '%s\n' "$errors" | sed "s/^/$EDIT_ERROR_PREFIX/"; printf '%s\n' "$text")"
    fi
    text="$(printf '%s\n' "$text" | "$DOTFILES_PATH/bin/edit")" || die "the editor failed"
    text="$(printf '%s\n' "$text" | grep -vF "$EDIT_ERROR_PREFIX" || true)"
    errors="$("$validator" "$text")"
    [[ -n "$errors" ]] || break
    log "The config is not valid. Reopening the editor."
  done
  printf '%s\n' "$text"
}

cmd_project_edit() {
  local name="$1"
  require_project "$name"
  local data project_yaml files
  data="$(project_config_data "$name")"
  project_yaml="$(jq --raw-output '."project.yaml"' <<<"$data")"
  files="$(jq --raw-output '.files' <<<"$data")"
  local edited
  if [[ "$opt_files" == true ]]; then
    edited="$(edit_until_valid files_rules_errors "$files")"
    if [[ "$edited" == "$files" ]]; then
      log "No changes"
      return
    fi
    write_project_config "$name" "$project_yaml" "$edited"
    log "Updated the file rules of $name"
  else
    edited="$(edit_until_valid project_yaml_errors "$project_yaml")"
    if [[ "$edited" == "$project_yaml" ]]; then
      log "No changes"
      return
    fi
    write_project_config "$name" "$edited" "$files"
    log "Updated the project.yaml of $name"
    checkout_sync_hints "$name" "$project_yaml" "$edited"
    regenerate_project_deployment "$name"
  fi
}

# Log how to apply the added or changed checkouts of an edited project.yaml
# Usage: checkout_sync_hints <project> <old-project-yaml> <new-project-yaml>
checkout_sync_hints() {
  local name="$1"
  local change path vcs url options
  while IFS=$'\t' read -r change path vcs url options; do
    case "$change" in
      sync)
        log "Checkout $path is new or has new options. Sync it with:"
        log "  dev project checkout sync --project $name --path $path"
        ;;
      url)
        log "The URL of checkout $path changed. Point a remote of the repository at $url"
        log "(\"git remote set-url\" or \"jj git remote set-url\") and sync it with:"
        log "  dev project checkout sync --project $name --path $path"
        log "Or delete the checkout and clone it again:"
        checkout_replace_hint "$name" "$path" "$vcs" "$url" "$options"
        ;;
      vcs)
        log "The VCS of checkout $path changed to $vcs. Convert the repository (e.g. with"
        log "\"jj git init --colocate\") and sync it with:"
        log "  dev project checkout sync --project $name --path $path"
        log "Or delete the checkout and clone it again:"
        checkout_replace_hint "$name" "$path" "$vcs" "$url" "$options"
        ;;
    esac
  done < <(checkout_changes "$2" "$3")
}

# Print "<change> TAB <path> TAB <vcs> TAB <url> TAB <options>" for each added or changed checkout
# of a new project.yaml, where <change> is "vcs", "url" or "sync" (added, or new options)
checkout_changes() {
  jq --raw-output --null-input --argjson old "$(printf '%s\n' "$1" | yaml_to_json)" \
    --argjson new "$(printf '%s\n' "$2" | yaml_to_json)" '
    ($old.checkouts // []) as $before
    | $new.checkouts // [] | .[]
    | . as $checkout
    | ($before | map(select(.path == $checkout.path)) | first) as $previous
    | if $previous == null then "sync"
      elif $previous.vcs != .vcs then "vcs"
      elif $previous.url != .url then "url"
      elif ($previous.options // {}) != (.options // {}) then "sync"
      else empty end
    | [., $checkout.path, $checkout.vcs, $checkout.url, ($checkout.options // {} | tojson)] | join("\t")
  '
}

checkout_replace_hint() {
  local name="$1"
  local path="$2"
  local vcs="$3"
  local url="$4"
  local options="$5"
  local add="dev project checkout add --project $name --path $path --vcs $vcs --url $url"
  local quote="'\\''"
  [[ "$options" == '{}' ]] || add+=" --options '${options//\'/$quote}'"
  log "  dev project checkout remove --project $name --path $path && $add"
}

cmd_project_delete() {
  local name="$1"
  require_project "$name"
  if [[ "$opt_keep_volume" == false ]]; then
    confirm_deletion "This will permanently delete project $name and its volume in namespace $namespace"
  fi
  local identity_key
  identity_key="$(project_ssh_identity_public_key "$name")"
  log "Deleting project $name"
  kube delete deployment "$(project_resource "$name")" --ignore-not-found --wait >&2
  kube delete pod "$(project_helper_pod "$name")" --ignore-not-found --wait=false >&2
  kube delete service "$(project_ssh_service "$name")" --ignore-not-found >&2
  kube delete secret "$(project_secret "$name")" "$(project_ssh_identity_secret "$name")" \
    "$(project_ssh_authorized_keys_secret "$name")" --ignore-not-found >&2
  kube delete configmap "$(project_resource "$name")" --ignore-not-found >&2
  if [[ "$opt_keep_volume" == false ]]; then
    kube delete persistentvolumeclaim "$(project_resource "$name")" --ignore-not-found --wait >&2
  else
    log "Keeping the volume $(project_resource "$name")"
  fi
  if [[ -n "$(setting "ssh-port.$name")" ]]; then
    unset_setting "ssh-port.$name"
    save_settings
  fi
  unregister_ssh_host "$name"
  if [[ -n "$identity_key" ]]; then
    log "Remove the SSH identity of $name from remote git hosts:"
    log "  $identity_key"
  fi
}

cmd_project_start() {
  local name="$1"
  require_project "$name"
  resolve_placement
  require_image
  if [[ -n "$opt_ssh_port" ]]; then
    [[ "$opt_ssh_port" =~ ^[0-9]+$ ]] || die "invalid SSH port: $opt_ssh_port"
    set_setting "ssh-port.$name" "$opt_ssh_port"
  fi
  local data
  data="$(project_config_data "$name")"
  validate_project_config "$name" "$(jq --raw-output '."project.yaml"' <<<"$data")" "$(jq --raw-output '.files' <<<"$data")"
  [[ -n "$(project_volume_size "$name")" ]] || die "project $name has no volume $(project_resource "$name")"

  ensure_namespace
  save_settings
  ensure_registry
  local tag
  tag="$(setting image-tag)"
  if ! registry_tags | grep -qxF "$tag"; then
    die "the registry does not contain dev:$tag (the registry loses its images when it restarts): run \"dev image build\""
  fi
  apply_project_deployment "$name" 1
  apply_project_ssh_service "$name"
  wait_for_project_container "$name"
  register_ssh_host "$name"
  log_project_startup "$name"
}

log_project_startup() {
  local name="$1"
  log "The project container of $name is running"
  log "  Shell:  dev project shell --project $name$(global_options_hint)"
  log "  SSH:    ssh $(ssh_host_alias "$name")"
}

# Print the global options of this invocation, for the hints that start and restart print
global_options_hint() {
  local hint=""
  [[ -n "$kubeconfig" ]] && hint+=" --kubeconfig $(shell_quote "$kubeconfig")"
  [[ -n "$context" ]] && hint+=" --context $(shell_quote "$context")"
  [[ "$namespace_from_option" == true ]] && hint+=" --namespace $(shell_quote "$namespace")"
  echo "$hint"
}

# Scale the Deployment of a project to zero, and wait until its pods are gone
stop_project_container() {
  local name="$1"
  [[ -n "$(project_replicas "$name")" ]] || return 0
  log "Stopping the project container of $name"
  kube scale deployment "$(project_resource "$name")" --replicas=0 >/dev/null
  kube wait --for=delete pod --selector "$PROJECT_LABEL=$name,app.kubernetes.io/component=workspace" --timeout=5m >/dev/null 2>&1 || true
}

cmd_project_stop() {
  local name="$1"
  require_project "$name"
  if ! project_running "$name"; then
    log "The project container of $name is not running"
    return
  fi
  stop_project_container "$name"
  log "The volume and the config of $name remain. Run \"dev project start --project $name\" to start it again."
}

cmd_project_restart() {
  local name="$1"
  require_project "$name"
  project_running "$name" || die "the project container of $name is not running: run \"dev project start --project $name\""
  log "Restarting the project container of $name"
  apply_project_deployment "$name" 1
  kube rollout restart "deployment/$(project_resource "$name")" >/dev/null
  wait_for_project_container "$name"
  log_project_startup "$name"
}

require_running_project() {
  local name="$1"
  validate_project_name "$name"
  project_running "$name" || die "the project container of $name is not running: run \"dev project start --project $name\""
}

cmd_project_shell() {
  local name="$1"
  require_running_project "$name"
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" exec --stdin --tty \
    "deployment/$(project_resource "$name")" --container dev -- \
    env "TERM=${TERM:-xterm-256color}" "COLORTERM=${COLORTERM:-}" \
    zsh -c 'cd "$DEV_PROJECT_ROOT" && exec zsh --login'
}

cmd_project_port_forward() {
  local name="$1"
  shift
  require_running_project "$name"
  local port
  for port in "$@"; do
    [[ "$port" =~ ^[0-9]+(:[0-9]+)?$ ]] || die "invalid port: $port (expected <port> or <local>:<remote>)"
  done
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" port-forward \
    --address "$opt_address" "deployment/$(project_resource "$name")" "$@"
}

cmd_project_logs() {
  local name="$1"
  validate_project_name "$name"
  local args=(logs "deployment/$(project_resource "$name")" --container "$opt_container")
  [[ "$opt_follow" == true ]] && args+=(--follow)
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" "${args[@]}"
}

cmd_project_proxy() {
  local name="$1"
  validate_project_name "$name"
  start_clipboard_servers
  exec "${DEV_KUBECTL:-kubectl}" ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" exec --stdin \
    "deployment/$(project_resource "$name")" --container dev -- nc localhost "$SSHD_PORT"
}
