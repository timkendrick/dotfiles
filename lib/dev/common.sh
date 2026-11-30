# shellcheck shell=bash
# Shared helpers: logging, cleanup, Kubernetes access, sides, settings and secrets

# Separators of the records that the pod script and the merge engine exchange
# Paths that contain these characters are not supported.
RS=$'\036'
US=$'\037'

log() {
  echo "[dev] $*" >&2
}

warn() {
  log "Warning: $*"
}

die() {
  log "Error: $*"
  exit 1
}

print_text() {
  printf '%s\n' "$1"
}

# Print the header of a report section
section_header() {
  printf '%s:\n' "$1"
}

# Print the lines of the items of a report section, indented, or a placeholder if there are none
# Usage: section_items <items> [<placeholder>]
section_items() {
  local items="$1"
  local placeholder="${2:-None}"
  if [[ -z "$items" ]]; then
    printf '  %s\n' "$placeholder"
    return
  fi
  local line
  while IFS= read -r line; do
    printf '  %s\n' "$line"
  done <<<"$items"
}

# Print a report section
# Usage: print_section <title> <items> [<placeholder>]
print_section() {
  section_header "$1"
  section_items "$2" "${3:-None}"
}

# Copy stdin to stdout with each line indented below the items of a report section, and dimmed if
# stderr is a terminal and NO_COLOR is not set
# A carriage return also starts a line, so that progress meters keep updating in place.
indent_tool_output() {
  local start="    " end=""
  if [[ -z "${NO_COLOR:-}" && -t 2 ]]; then
    start=$'    \e[2m'
    end=$'\e[22m'
  fi
  START="$start" END="$end" perl -e '
    $| = 1;
    my ($line_start, $open) = (1, 0);
    while (sysread(STDIN, my $chunk, 4096)) {
      for my $char (split //, $chunk) {
        if ($char eq "\n" || $char eq "\r") {
          print $ENV{END} if $open;
          ($line_start, $open) = (1, 0);
        } elsif ($line_start) {
          print $ENV{START};
          ($line_start, $open) = (0, 1);
        }
        print $char;
      }
    }
    print $ENV{END} if $open;
  '
}

# Run a command with its stderr passed through indent_tool_output
# Usage: with_indented_stderr <command> [<argument>...]
with_indented_stderr() {
  { "$@" 2>&1 1>&3 3>&- | indent_tool_output >&2; } 3>&1
}

# Print the non-empty lines of stdin as a JSON array of strings
lines_to_json() {
  jq --raw-input --slurp 'split("\n") | map(select(. != ""))'
}

# Warn that data is about to be deleted, and wait for the user to abort with Ctrl+C
# --yes skips the wait.
confirm_deletion() {
  local message="$1"
  [[ "$opt_yes" == false ]] || return 0
  if [[ -x "$DOTFILES_PATH/bin/countdown" ]]; then
    "$DOTFILES_PATH/bin/countdown" "$message" --timeout="$CONFIRMATION_TIMEOUT"
  else
    log "Warning: $message. Press Ctrl+C within $CONFIRMATION_TIMEOUT seconds to abort."
    sleep "$CONFIRMATION_TIMEOUT"
  fi
}

# Wait for Enter before a change. Ctrl+C aborts.
confirm_continue() {
  local message="$1"
  [[ "$opt_yes" == false ]] || return 0
  log "$message"
  log "Press Enter to continue, or Ctrl+C to abort."
  read -r _ </dev/tty || die "cannot read the confirmation from the terminal: use --yes"
}

# Print a string as a DNS label: lowercase letters, digits and hyphens
# Everything from the first @ is removed (e.g. "Jane.Doe@corp.example" becomes "jane-doe").
dns_label() {
  local value="${1%%@*}"
  value="$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-')"
  value="$(printf '%s' "$value" | sed -e 's/^-*//' -e 's/-*$//')"
  value="${value:0:63}"
  [[ -n "$value" ]] || die "cannot derive a DNS label from '$1'"
  echo "$value"
}

# Print a string as a single-quoted shell word
shell_quote() {
  local value="$1"
  printf "'%s'" "${value//\'/\'\\\'\'}"
}

# Print a string as a JSON string
json_string() {
  jq --null-input --arg value "$1" '$value'
}

is_valid_env_name() {
  [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

# Return 0 if a comma-separated list contains a value
list_contains() {
  [[ ",$1," == *",$2,"* ]]
}

base64_encode() {
  base64 | tr -d '\n'
}

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------

cleanup_commands=()
# Private temporary directory of the current command, removed on exit
work_dir=""

# Run a command when the script exits, including on an error or an interrupt
# Commands run in reverse order of registration.
add_cleanup() {
  cleanup_commands+=("$1")
}

run_cleanup() {
  local index
  for ((index = ${#cleanup_commands[@]} - 1; index >= 0; index--)); do
    eval "${cleanup_commands[$index]}" || true
  done
  cleanup_commands=()
}

# Create the private temporary directory of the current command, if it does not exist yet
ensure_work_dir() {
  [[ -z "$work_dir" ]] || return 0
  work_dir="$(mktemp -d)"
  chmod 700 "$work_dir"
  add_cleanup 'rm -rf "$work_dir"'
}

# ---------------------------------------------------------------------------
# Kubernetes access
# ---------------------------------------------------------------------------

kube() {
  kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" "$@"
}

# Print the kubeconfig context that kubectl uses
resolve_context() {
  if [[ -n "$context" ]]; then
    echo "$context"
    return
  fi
  kubectl ${kube_args[@]+"${kube_args[@]}"} config current-context
}

# Print the KUBECONFIG value that selects the current kubeconfig files, with absolute paths
resolve_kubeconfig() {
  local paths="${kubeconfig:-${KUBECONFIG:-}}"
  [[ -n "$paths" ]] || return 0
  local resolved=() path
  local IFS=:
  for path in $paths; do
    [[ -n "$path" ]] || continue
    resolved+=("$(realpath "$path")")
  done
  echo "${resolved[*]}"
}

# Forward a free local port to a port of a resource. Sets forward_pid and forward_port.
# Usage: start_port_forward <resource> <port> <description>
start_port_forward() {
  local resource="$1"
  local port="$2"
  local description="$3"
  local output
  output="$(mktemp)"
  kube port-forward --address 127.0.0.1 "$resource" ":$port" </dev/null >"$output" 2>&1 &
  forward_pid=$!
  forward_port=""
  local _
  for _ in {1..100}; do
    forward_port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$output" | head -n 1)"
    [[ -z "$forward_port" ]] || break
    kill -0 "$forward_pid" 2>/dev/null || break
    sleep 0.1
  done
  if [[ -z "$forward_port" ]]; then
    log "Warning: cannot forward a port to $description: $(tr '\n' ' ' <"$output")"
    rm -f "$output"
    stop_port_forward
    return 1
  fi
  rm -f "$output"
}

stop_port_forward() {
  [[ -n "$forward_pid" ]] || return 0
  kill "$forward_pid" 2>/dev/null || true
  wait "$forward_pid" 2>/dev/null || true
  forward_pid=""
}

# Write a kubeconfig file that contains only the current context, for tools that cannot select a context
write_minified_kubeconfig() {
  local path="$1"
  kubectl ${kube_args[@]+"${kube_args[@]}"} config view --minify --flatten >"$path"
  chmod 600 "$path"
}

ensure_namespace() {
  if ! kubectl ${kube_args[@]+"${kube_args[@]}"} get namespace "$namespace" >/dev/null 2>&1; then
    log "Creating namespace $namespace"
    kubectl ${kube_args[@]+"${kube_args[@]}"} create namespace "$namespace" >/dev/null
  fi
}

resource_exists() {
  kube get "$@" >/dev/null 2>&1
}

# Return 0 if a resource has the label that dev adds to the resources that it creates
is_dev_resource() {
  local value
  value="$(kube get "$@" --output 'jsonpath={.metadata.labels.app\.kubernetes\.io/part-of}' 2>/dev/null)" || return 1
  [[ "$value" == dev ]]
}

# ---------------------------------------------------------------------------
# Sides
# ---------------------------------------------------------------------------

# Make a side (<context>[/<namespace>]) the target of the following Kubernetes calls
# The namespace defaults to the namespace of the global options.
select_side() {
  local side="$1"
  [[ -n "$side" ]] || die "missing side"
  local side_context="${side%%/*}"
  local side_namespace="$default_namespace"
  if [[ "$side" == */* ]]; then
    side_namespace="${side#*/}"
  fi
  [[ -n "$side_context" && -n "$side_namespace" && "$side_namespace" != */* ]] \
    || die "invalid side: $side (expected <context>[/<namespace>])"
  context="$side_context"
  namespace="$side_namespace"
  kube_args=()
  [[ -n "$kubeconfig" ]] && kube_args+=(--kubeconfig "$kubeconfig")
  kube_args+=(--context "$context")
  load_settings
  require_setup
}

# Print the name of the current side
current_side() {
  echo "$(resolve_context)/$namespace"
}

# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------

settings_json='{}'
# Set by load_settings: "configmap" or "namespace" if the settings ConfigMap or the namespace does
# not exist, and empty otherwise
settings_missing=""

# Load the settings of the namespace
# A missing settings ConfigMap or namespace gives empty settings. Exit with an error if kubectl fails
# for another reason.
load_settings() {
  ensure_work_dir
  local errors="$work_dir/settings-errors" configmap
  settings_missing=""
  if configmap="$(kube get configmap "$SETTINGS_CONFIGMAP" --output json 2>"$errors")"; then
    settings_json="$(jq '.data // {}' <<<"$configmap")" || die "the $SETTINGS_CONFIGMAP ConfigMap of namespace $namespace is not valid JSON"
    return
  fi
  settings_json='{}'
  local message
  message="$(cat "$errors")"
  case "$message" in
    *"(NotFound): configmaps \"$SETTINGS_CONFIGMAP\" not found"*) settings_missing=configmap ;;
    *"(NotFound): namespaces \"$namespace\" not found"*) settings_missing=namespace ;;
    *) die "cannot read the settings of namespace $namespace of $(resolve_context):"$'\n'"  ${message//$'\n'/$'\n'  }" ;;
  esac
}

setting() {
  jq --raw-output --arg key "$1" '.[$key] // empty' <<<"$settings_json"
}

set_setting() {
  settings_json="$(jq --arg key "$1" --arg value "$2" '.[$key] = $value' <<<"$settings_json")"
}

unset_setting() {
  settings_json="$(jq --arg key "$1" 'del(.[$key])' <<<"$settings_json")"
}

save_settings() {
  jq --null-input \
    --arg name "$SETTINGS_CONFIGMAP" \
    --argjson data "$settings_json" \
    '{
      apiVersion: "v1",
      kind: "ConfigMap",
      metadata: {name: $name, labels: {"app.kubernetes.io/part-of": "dev"}},
      data: $data
    }' | kube apply --filename - >/dev/null
}

# Exit with an error unless "dev namespace setup" stored the settings of the namespace
require_setup() {
  if [[ -z "$(setting engine)" ]]; then
    if [[ "$settings_missing" == namespace ]]; then
      die "namespace $namespace does not exist on $(resolve_context): run \"dev namespace setup\""
    fi
    die "namespace $namespace of $(resolve_context) is not set up: run \"dev namespace setup\""
  fi
  [[ -n "$(setting cluster-access)" ]] \
    || die "namespace $namespace of $(resolve_context) has no cluster access setting: run \"dev namespace setup --cluster-access none|namespace|cluster\""
}

# Exit with an error unless the namespace has a built image
require_image() {
  [[ -n "$(setting image-tag)" ]] || die "no image has been built in namespace $namespace of $(resolve_context): run \"dev image build\" first"
}

registry_push_host() {
  echo "registry.$namespace.svc:$(setting registry-port)"
}

registry_pull_host() {
  echo "localhost:$(setting registry-port)"
}

# Return 0 if the dev image lives in the image store of the node's Docker daemon instead of the registry
# Engine "host" has no registry. Its pods run images from the image store of the node's Docker daemon.
uses_node_image_store() {
  [[ "$(setting engine)" == host ]]
}

# Print the repository of the dev image of the namespace in the node's Docker daemon
node_image_repository() {
  echo "$NODE_IMAGE_PREFIX$namespace"
}

# Print the repository of the dev image, as the pods refer to it
dev_image_repository() {
  if uses_node_image_store; then
    node_image_repository
  else
    echo "$(registry_pull_host)/dev"
  fi
}

# Print the dev image of the last build, as the pods refer to it
dev_image() {
  echo "$(dev_image_repository):$(setting image-tag)"
}

# Print the pull policy of the pods that run the dev image
# The kubelet cannot pull an image of the node's image store, so a missing image fails at once.
dev_image_pull_policy() {
  if uses_node_image_store; then
    echo Never
  else
    echo IfNotPresent
  fi
}

# Print the space-separated names of the secrets that "dev namespace env mount" added
mounted_env_secrets() {
  setting env-secrets
}

# The home directory matches the macOS home directory path, so that tools that key state by absolute path see the same paths on both machines
user_home() {
  echo "/Users/$(setting username)"
}

# ---------------------------------------------------------------------------
# Secrets
# ---------------------------------------------------------------------------

# Print the JSON data of a secret, or an empty object if the secret does not exist
secret_data() {
  kube get secret "$1" --output json 2>/dev/null | jq '.data // {}' || echo '{}'
}

# Replace the data of a secret with the given base64-encoded JSON object, creating the secret if needed
# Usage: write_secret_data <secret> <data> [<label>=<value>...]
write_secret_data() {
  local secret="$1"
  local data="$2"
  shift 2
  local labels='{"app.kubernetes.io/part-of": "dev"}' label
  for label in "$@"; do
    labels="$(jq --arg key "${label%%=*}" --arg value "${label#*=}" '.[$key] = $value' <<<"$labels")"
  done
  local existing
  if existing="$(kube get secret "$secret" --output json 2>/dev/null)"; then
    jq --argjson data "$data" --argjson labels "$labels" '.data = $data | .metadata.labels += $labels' <<<"$existing" \
      | kube replace --filename - >/dev/null
  else
    jq --null-input --arg name "$secret" --argjson data "$data" --argjson labels "$labels" \
      '{apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: $name, labels: $labels}, data: $data}' \
      | kube create --filename - >/dev/null
  fi
}
