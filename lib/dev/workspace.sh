# shellcheck shell=bash
# Dev container lifecycle and access

# Print the path of the default SSH public key, if one exists
default_ssh_public_key() {
  local algorithm path
  # Default identity files of OpenSSH, in its order of preference
  for algorithm in ed25519 ed25519_sk ecdsa ecdsa_sk rsa; do
    path="$HOME/.ssh/id_$algorithm.pub"
    if [[ -f "$path" ]]; then
      echo "$path"
      return
    fi
  done
}

apply_ssh_public_key() {
  local path="$opt_ssh_public_key"
  if [[ -z "$path" ]]; then
    path="$(default_ssh_public_key)"
  fi
  if [[ -z "$path" ]]; then
    if ! resource_exists secret "$SSH_SECRET"; then
      log "Warning: no SSH public key found. Use --ssh-public-key <path> to allow SSH connections."
    fi
    return
  fi
  [[ -f "$path" ]] || die "SSH public key not found: $path"
  log "Authorizing SSH public key $path"
  kube create secret generic "$SSH_SECRET" --from-file "authorized_keys=$path" --dry-run=client --output json \
    | jq '.metadata.labels = {"app.kubernetes.io/part-of": "dev"}' \
    | kube apply --filename - >/dev/null
}

apply_ssh_service() {
  local port
  port="$(setting ssh-port)"
  if [[ -z "$port" || "$port" == 0 ]]; then
    kube delete service dev-ssh --ignore-not-found >/dev/null
    return
  fi
  jq --null-input --argjson port "$port" --argjson target "$SSHD_PORT" '{
    apiVersion: "v1",
    kind: "Service",
    metadata: {name: "dev-ssh", labels: {"app.kubernetes.io/part-of": "dev"}},
    spec: {
      type: "LoadBalancer",
      selector: {"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": "workspace"},
      ports: [{name: "ssh", port: $port, targetPort: $target}]
    }
  }' | kube apply --filename - >/dev/null
  log "SSH server exposed on port $port of the cluster load balancer"
}

# Print a path that survives tool upgrades, for an executable in a versioned install directory
# If an ancestor directory has a sibling "latest" link to that ancestor (as mise creates for tools
# that use the latest version), the path goes through the link instead.
# Example: .../installs/kubectl/1.37.2/kubectl becomes .../installs/kubectl/latest/kubectl
version_independent_path() {
  local path="$1"
  local dir="${path%/*}"
  local suffix="${path##*/}"
  while [[ -n "$dir" && "$dir" != / ]]; do
    local latest="${dir%/*}/latest"
    if [[ -L "$latest" && "$(realpath "$latest")" == "$(realpath "$dir")" && "$latest" != "$dir" ]]; then
      echo "$latest/$suffix"
      return
    fi
    suffix="${dir##*/}/$suffix"
    dir="${dir%/*}"
  done
  echo "$path"
}

ssh_host_alias() {
  echo "$namespace.$(dns_label "$(resolve_context)").k8s"
}

register_ssh_host() {
  local alias proxy_command kubectl_path kubeconfig_value context_name
  alias="$(ssh_host_alias)"
  context_name="$(resolve_context)"
  kubectl_path="$(version_independent_path "$(command -v kubectl)")"
  kubeconfig_value="$(resolve_kubeconfig)"
  proxy_command="env"
  if [[ -n "$kubeconfig_value" ]]; then
    proxy_command+=" KUBECONFIG=$(shell_quote "$kubeconfig_value")"
  fi
  proxy_command+=" DEV_KUBECTL=$(shell_quote "$kubectl_path")"
  proxy_command+=" $(shell_quote "$DEV_SCRIPT_PATH") proxy"
  proxy_command+=" --context $(shell_quote "$context_name") --namespace $(shell_quote "$namespace")"
  # ssh expands % tokens in ProxyCommand
  proxy_command="${proxy_command//%/%%}"
  local clipboard_options=()
  if [[ "$(uname)" == Darwin ]]; then
    local kind
    for kind in copy paste; do
      clipboard_options+=(--option "RemoteForward=$CLIPBOARD_REMOTE_PREFIX-$kind.sock $CLIPBOARD_DIR/$kind.sock")
    done
    clipboard_options+=(--option StreamLocalBindUnlink=yes --option ExitOnForwardFailure=no)
  fi
  "$DOTFILES_PATH/bin/ssh-hosts" add "$alias" \
    --proxy-command "$proxy_command" \
    --user "$(setting username)" \
    --option ServerAliveInterval=30 \
    ${clipboard_options[@]+"${clipboard_options[@]}"}
}

# Apply all manifests and wait for the dev container
apply_dev_container() {
  apply_components registry workspace
  apply_ssh_service
  log "Waiting for the dev container"
  kube rollout status deployment/dev --timeout=10m >&2
}

log_startup() {
  log "The dev container is running"
  log "  Shell:  dev shell$(global_options_hint)"
  log "  SSH:    ssh $(ssh_host_alias)"
}

cmd_start() {
  resolve_placement
  if [[ -n "$opt_tag" ]]; then
    set_setting image-tag "$opt_tag"
  fi
  local tag
  tag="$(setting image-tag)"
  [[ -n "$tag" ]] || die "no image has been built in namespace $namespace: run \"dev build\" first"
  if [[ -n "$opt_ssh_port" ]]; then
    [[ "$opt_ssh_port" =~ ^[0-9]+$ ]] || die "invalid SSH port: $opt_ssh_port"
    set_setting ssh-port "$opt_ssh_port"
  fi

  ensure_namespace
  save_settings
  apply_components registry
  wait_for_registry
  if ! registry_tags | grep -qxF "$tag"; then
    die "the registry does not contain dev:$tag (the registry loses its images when it restarts): run \"dev build\""
  fi
  apply_ssh_public_key
  apply_dev_container
  register_ssh_host

  log_startup
}

cmd_restart() {
  resource_exists deployment dev || die "the dev container does not exist: run \"dev start\""
  log "Restarting the dev container"
  kube rollout restart deployment/dev >/dev/null
  kube rollout status deployment/dev --timeout=10m >&2
  log_startup
}

# Print the global options of this invocation, for the hints that start and restart print
global_options_hint() {
  local hint=""
  [[ -n "$kubeconfig" ]] && hint+=" --kubeconfig $(shell_quote "$kubeconfig")"
  [[ -n "$context" ]] && hint+=" --context $(shell_quote "$context")"
  [[ "$namespace_from_option" == true ]] && hint+=" --namespace $(shell_quote "$namespace")"
  echo "$hint"
}

# ---------------------------------------------------------------------------
# shell, port-forward, status, logs, proxy
# ---------------------------------------------------------------------------

cmd_shell() {
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" exec --stdin --tty deployment/dev --container dev -- \
    env "TERM=${TERM:-xterm-256color}" "COLORTERM=${COLORTERM:-}" zsh --login
}

cmd_port_forward() {
  [[ ${#positionals[@]} -ge 1 ]] || { usage >&2; exit 1; }
  local port
  for port in "${positionals[@]}"; do
    [[ "$port" =~ ^[0-9]+(:[0-9]+)?$ ]] || die "invalid port: $port (expected <port> or <local>:<remote>)"
  done
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" port-forward \
    --address "$opt_address" deployment/dev "${positionals[@]}"
}

cmd_status() {
  local alias
  alias="$(ssh_host_alias)"
  echo "Namespace:      $namespace"
  echo "Node:           $(setting node)"
  echo "Registry:       push to $(registry_push_host), pull from $(registry_pull_host)"
  echo "Image tag:      $(setting image-tag)"
  echo "Env secrets:    $DEFAULT_ENV_SECRET $(mounted_env_secrets)"
  local plugins
  plugins="$(plugin_file_names | xargs)"
  echo "Plugins:        ${plugins:-(none)}"
  if [[ -n "$(setting ssh-port)" && "$(setting ssh-port)" != 0 ]]; then
    echo "SSH port:       $(setting ssh-port)"
  fi
  if "$DOTFILES_PATH/bin/ssh-hosts" list | cut -f1 | grep -qxF "$alias"; then
    echo "SSH host:       $alias"
  else
    echo "SSH host:       (not registered)"
  fi
  echo
  kube get deployments,pods,services,persistentvolumeclaims --selector "$PART_OF_LABEL" --output wide
  echo
  echo "Registry tags:"
  registry_tags | sed 's/^/  /' || true
}

cmd_logs() {
  local deployment=dev
  [[ "$opt_container" == registry ]] && deployment=registry
  local args=(logs "deployment/$deployment" --container "$opt_container")
  [[ "$opt_follow" == true ]] && args+=(--follow)
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" "${args[@]}"
}

# Serve the macOS clipboard on the Unix sockets that SSH forwards into the dev container
# Each socket runs pbcopy or pbpaste per connection. The servers keep running after SSH exits, and
# later connections reuse them.
start_clipboard_servers() {
  [[ "$(uname)" == Darwin ]] || return 0
  command -v socat >/dev/null || return 0
  mkdir -p "$CLIPBOARD_DIR"
  chmod 700 "$CLIPBOARD_DIR"
  local kind pid_file
  for kind in copy paste; do
    pid_file="$CLIPBOARD_DIR/$kind.pid"
    if [[ -f "$pid_file" ]] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then
      continue
    fi
    # Detach from stdin and stdout, which carry the SSH connection
    LANG="${LANG:-en_US.UTF-8}" nohup socat \
      "UNIX-LISTEN:$CLIPBOARD_DIR/$kind.sock,fork,unlink-early,mode=600" \
      "EXEC:/usr/bin/pb$kind" </dev/null >/dev/null 2>&1 &
    echo $! >"$pid_file"
  done
}

cmd_proxy() {
  start_clipboard_servers
  exec "${DEV_KUBECTL:-kubectl}" ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" exec --stdin deployment/dev --container dev -- \
    nc localhost "$SSHD_PORT"
}

# ---------------------------------------------------------------------------
# stop
# ---------------------------------------------------------------------------

remove_dev_container() {
  log "Removing the dev container"
  kube delete deployment dev --ignore-not-found --wait >&2
}

# Return 0 if a resource has the label that dev adds to the resources that it creates
is_dev_resource() {
  local value
  value="$(kube get "$@" --output 'jsonpath={.metadata.labels.app\.kubernetes\.io/part-of}' 2>/dev/null)" || return 1
  [[ "$value" == dev ]]
}

# Remove the home directory and the secrets that a backup contains
remove_user_data() {
  remove_dev_container
  log "Removing the home directory"
  kube delete persistentvolumeclaim "$HOME_PVC" --ignore-not-found --wait >&2
  log "Removing the env and plugin secrets"
  kube delete secret "$DEFAULT_ENV_SECRET" "$PLUGINS_SECRET" --ignore-not-found >&2
  local secret
  for secret in $(mounted_env_secrets); do
    if is_dev_resource secret "$secret"; then
      kube delete secret "$secret" --ignore-not-found >&2
    else
      log "Keeping $secret, which dev did not create"
    fi
  done
  if [[ -n "$(mounted_env_secrets)" ]]; then
    set_setting env-secrets ""
    save_settings
  fi
}

remove_infrastructure() {
  log "Removing the registry, the SSH key and the settings"
  kube delete deployment/registry service/registry --ignore-not-found --wait >&2
  kube delete service dev-ssh --ignore-not-found >&2
  kube delete secret "$SSH_SECRET" --ignore-not-found >&2
  kube delete configmap --selector "$PART_OF_LABEL" >&2
  "$DOTFILES_PATH/bin/ssh-hosts" remove "$(ssh_host_alias)"
}

cmd_stop() {
  remove_dev_container
  log "The home directory, the secrets and the registry remain. Run \"dev start\" to start the dev container again."
}

cmd_reset() {
  confirm_deletion "This will permanently delete the home directory and the env and plugin secrets of namespace $namespace"
  remove_user_data
  log "Run \"dev start\" to start the dev container with an empty home directory"
}

cmd_destroy() {
  confirm_deletion "This will permanently delete the home directory, the secrets, the registry and the settings of namespace $namespace"
  remove_user_data
  remove_infrastructure
}

