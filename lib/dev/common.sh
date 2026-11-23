# shellcheck shell=bash
# Shared helpers: logging, Kubernetes access and namespace settings

log() {
  echo "[dev] $*" >&2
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

die() {
  log "Error: $*"
  exit 1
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

# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------

settings_json='{}'

load_settings() {
  settings_json="$(kube get configmap "$SETTINGS_CONFIGMAP" --output json 2>/dev/null | jq '.data // {}')" || settings_json='{}'
  [[ -n "$settings_json" ]] || settings_json='{}'
}

setting() {
  jq --raw-output --arg key "$1" '.[$key] // empty' <<<"$settings_json"
}

set_setting() {
  settings_json="$(jq --arg key "$1" --arg value "$2" '.[$key] = $value' <<<"$settings_json")"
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

# Resolve the node, registry port and user name from the options, the stored settings and the cluster
resolve_placement() {
  if [[ -z "$opt_node" ]]; then
    opt_node="$(setting node)"
  fi
  if [[ -z "$opt_node" ]]; then
    local nodes
    nodes="$(kubectl ${kube_args[@]+"${kube_args[@]}"} get nodes --output name)"
    if [[ "$(printf '%s\n' "$nodes" | grep -c .)" -ne 1 ]]; then
      die "the cluster has several nodes: select one with --node <name>"
    fi
    opt_node="${nodes#node/}"
  fi
  if [[ -z "$opt_registry_port" ]]; then
    opt_registry_port="$(setting registry-port)"
  fi
  opt_registry_port="${opt_registry_port:-$DEFAULT_REGISTRY_PORT}"
  [[ "$opt_registry_port" =~ ^[0-9]+$ ]] || die "invalid registry port: $opt_registry_port"
  username="$(setting username)"
  if [[ -z "$username" ]]; then
    username="$(dns_label "$(whoami)")"
  fi
  set_setting node "$opt_node"
  set_setting registry-port "$opt_registry_port"
  set_setting username "$username"
}

registry_push_host() {
  echo "registry.$namespace.svc:$(setting registry-port)"
}

registry_pull_host() {
  echo "localhost:$(setting registry-port)"
}

# Print the space-separated names of the secrets that "dev env mount" added
mounted_env_secrets() {
  setting env-secrets
}

