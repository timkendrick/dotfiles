# shellcheck shell=bash
# Namespace setup, status, reset and destroy

# Print the only node of the cluster, or exit with an error if the cluster has several nodes
single_node() {
  local nodes
  nodes="$(kubectl ${kube_args[@]+"${kube_args[@]}"} get nodes --output name)"
  [[ "$(printf '%s\n' "$nodes" | grep -c .)" -eq 1 ]] || die "the cluster has several nodes: select one with --node <name>"
  echo "${nodes#node/}"
}

# Exit with an error if the namespace has resources that dev did not create, with the names that setup uses
check_setup_name_clashes() {
  local clashes=() resource
  for resource in "configmap/$SETTINGS_CONFIGMAP" deployment/registry service/registry; do
    if resource_exists "$resource" && ! is_dev_resource "$resource"; then
      clashes+=("$resource")
    fi
  done
  [[ ${#clashes[@]} -eq 0 ]] || die "namespace $namespace has resources that dev did not create: ${clashes[*]}"
}

cmd_namespace_setup() {
  check_setup_name_clashes
  local previous_engine node port engine username
  previous_engine="$(setting engine)"
  node="$(setting node)"
  if [[ -n "$node" && -n "$opt_node" && "$opt_node" != "$node" ]]; then
    die "namespace $namespace runs on node $node: run \"dev namespace destroy\" before a setup on another node"
  fi
  [[ -n "$node" ]] || node="$opt_node"
  [[ -n "$node" ]] || node="$(single_node)"
  port="$(setting registry-port)"
  if [[ -n "$port" && -n "$opt_registry_port" && "$opt_registry_port" != "$port" ]]; then
    die "the registry of namespace $namespace listens on port $port: run \"dev namespace destroy\" before a setup with another port"
  fi
  [[ -n "$port" ]] || port="${opt_registry_port:-$DEFAULT_REGISTRY_PORT}"
  [[ "$port" =~ ^[0-9]+$ ]] || die "invalid registry port: $port"
  engine="${opt_engine:-$previous_engine}"
  [[ -n "$engine" ]] || die "the first setup of namespace $namespace requires --engine buildkit|docker|host"
  if [[ "$engine" == host ]]; then
    local runtime
    runtime="$(kubectl ${kube_args[@]+"${kube_args[@]}"} get node "$node" --output 'jsonpath={.status.nodeInfo.containerRuntimeVersion}')"
    [[ "$runtime" == docker://* ]] || die "the host engine needs a node that runs Docker, but node $node runs ${runtime:-an unknown runtime}"
  fi
  username="$(setting username)"
  [[ -n "$username" ]] || username="$(dns_label "$(whoami)")"

  ensure_namespace
  set_setting engine "$engine"
  set_setting node "$node"
  set_setting registry-port "$port"
  set_setting username "$username"
  save_settings
  ensure_registry
  log "Namespace $namespace runs on node $node with the $engine engine"

  [[ "$engine" != "$previous_engine" ]] || return 0
  local running
  running="$(running_projects)"
  [[ -n "$running" ]] || return 0
  log "Restart the running project containers to apply the engine:"
  local name
  for name in $running; do
    log "  dev project restart --project $name$(global_options_hint)"
  done
}

cmd_namespace_status() {
  local engine
  engine="$(setting engine)"
  echo "Namespace:      $namespace"
  echo "Engine:         ${engine:-(not set up)}"
  echo "Node:           $(setting node)"
  echo "Registry:       push to $(registry_push_host), pull from $(registry_pull_host)"
  echo "Image tag:      $(setting image-tag)"
  echo "Env secrets:    $DEFAULT_ENV_SECRET $(mounted_env_secrets)"
  local plugins
  plugins="$(plugin_file_names | xargs)"
  echo "Plugins:        ${plugins:-(none)}"
  local state_size
  state_size="$(kube get persistentvolumeclaim "$STATE_PVC" --output 'jsonpath={.spec.resources.requests.storage}' 2>/dev/null || true)"
  echo "State volume:   ${state_size:-(none)}"
  echo "Persisted:      $(persisted_state_dirs | xargs)"
  echo
  echo "Projects:"
  cmd_project_list 2>&1 | sed 's/^/  /'
  echo
  kube get deployments,pods,services,persistentvolumeclaims --selector "$PART_OF_LABEL" --output wide
  echo
  echo "Registry tags:"
  registry_tags | sed 's/^/  /' || true
}

# Delete all projects, the state volume, and the env and plugin secrets
remove_user_data() {
  local name
  for name in $(project_names); do
    unregister_ssh_host "$name"
    unset_setting "ssh-port.$name"
  done
  log "Deleting the projects"
  kube delete deployments,pods,services,configmaps,secrets,persistentvolumeclaims \
    --selector "$PROJECT_LABEL" --ignore-not-found --wait >&2
  log "Deleting the state volume"
  kube delete pod "$STATE_HELPER_POD" --ignore-not-found --wait >&2
  kube delete persistentvolumeclaim "$STATE_PVC" --ignore-not-found --wait >&2
  log "Deleting the env and plugin secrets"
  kube delete secret "$DEFAULT_ENV_SECRET" "$PLUGINS_SECRET" --ignore-not-found >&2
  local secret
  for secret in $(mounted_env_secrets); do
    if is_dev_resource secret "$secret"; then
      kube delete secret "$secret" --ignore-not-found >&2
    else
      log "Keeping $secret, which dev did not create"
    fi
  done
  set_setting env-secrets ""
  if resource_exists configmap "$SETTINGS_CONFIGMAP"; then
    save_settings
  fi
}

remove_infrastructure() {
  log "Deleting the registry and the settings"
  kube delete deployments,services --selector "$PART_OF_LABEL,app.kubernetes.io/component=registry" --wait >&2
  kube delete configmap --selector "$PART_OF_LABEL" >&2
}

cmd_namespace_reset() {
  confirm_deletion "This will permanently delete all projects, the state volume and the env and plugin secrets of namespace $namespace"
  remove_user_data
  log "The registry and the settings remain"
}

cmd_namespace_destroy() {
  confirm_deletion "This will permanently delete all projects, the state volume, the secrets, the registry and the settings of namespace $namespace"
  remove_user_data
  remove_infrastructure
}
