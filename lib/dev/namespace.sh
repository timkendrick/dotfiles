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
  for resource in "configmap/$SETTINGS_CONFIGMAP" deployment/registry service/registry $(cluster_access_resources); do
    if resource_exists "$resource" && ! is_dev_resource "$resource"; then
      clashes+=("$resource")
    fi
  done
  [[ ${#clashes[@]} -eq 0 ]] || die "namespace $namespace has resources that dev did not create: ${clashes[*]}"
}

# Print where an engine stores the dev image: "node" for the node's Docker daemon, "registry" otherwise
# A namespace without an engine used the registry.
engine_image_store() {
  if [[ "$1" == host ]]; then
    echo node
  else
    echo registry
  fi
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
  local access context_name
  access="${opt_cluster_access:-$(setting cluster-access)}"
  [[ -n "$access" ]] || die "namespace $namespace has no cluster access setting: the setup requires --cluster-access none|namespace|cluster"
  context_name="$(setting context-name)"
  [[ -n "$context_name" ]] || context_name="$(resolve_context)"
  if [[ "$engine" == host ]]; then
    local runtime
    runtime="$(kubectl ${kube_args[@]+"${kube_args[@]}"} get node "$node" --output 'jsonpath={.status.nodeInfo.containerRuntimeVersion}')"
    [[ "$runtime" == docker://* ]] || die "the host engine needs a node that runs Docker, but node $node runs ${runtime:-an unknown runtime}"
  fi
  username="$(setting username)"
  [[ -n "$username" ]] || username="$(dns_label "$(whoami)")"
  local store_changes=false
  [[ "$(engine_image_store "$previous_engine")" == "$(engine_image_store "$engine")" ]] || store_changes=true

  ensure_namespace
  if [[ "$store_changes" == true && "$(engine_image_store "$previous_engine")" == node ]]; then
    remove_all_node_images || warn "some dev images remain on node $node"
  fi
  apply_cluster_access "$access"
  set_setting engine "$engine"
  set_setting cluster-access "$access"
  set_setting context-name "$context_name"
  set_setting node "$node"
  set_setting registry-port "$port"
  set_setting username "$username"
  [[ "$store_changes" == false ]] || unset_setting image-tag
  save_settings
  if uses_node_image_store; then
    if resource_exists deployment registry; then
      log "Deleting the registry: engine host stores the dev image in the Docker daemon of node $node"
      delete_registry
    fi
  else
    ensure_registry
  fi
  log "Namespace $namespace runs on node $node with the $engine engine and cluster access $access"

  if [[ "$store_changes" == true && -n "$previous_engine" ]]; then
    log "The $engine engine stores the dev image elsewhere: run \"dev image build$(global_options_hint)\""
  fi
  local restarts=() name
  for name in $(running_projects); do
    if [[ "$engine" != "$previous_engine" ]] || project_access_outdated "$name" "$access"; then
      restarts+=("$name")
    fi
  done
  [[ ${#restarts[@]} -gt 0 ]] || return 0
  log "Restart the running project containers to apply the settings:"
  for name in "${restarts[@]}"; do
    log "  dev project restart --project $name$(global_options_hint)"
  done
}

cmd_namespace_status() {
  local engine
  engine="$(setting engine)"
  echo "Namespace:      $namespace"
  echo "Engine:         ${engine:-(not set up)}"
  echo "Node:           $(setting node)"
  echo "Cluster access: $(setting cluster-access)"
  echo "Context name:   $(setting context-name)"
  if uses_node_image_store; then
    echo "Registry:       (none: the Docker daemon of the node stores $(node_image_repository))"
  else
    echo "Registry:       push to $(registry_push_host), pull from $(registry_pull_host)"
  fi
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
  if uses_node_image_store; then
    open_node_docker
    echo "Dev image tags on node $(setting node):"
    node_image_tags | sed 's/^/  /' || true
  else
    echo "Registry tags:"
    registry_tags | sed 's/^/  /' || true
  fi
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
  if uses_node_image_store; then
    log "Deleting the dev images of namespace $namespace from node $(setting node)"
    remove_all_node_images || warn "some dev images remain on node $(setting node)"
  fi
  log "Deleting the registry, the cluster access and the settings"
  delete_registry
  delete_cluster_access
  kube delete configmap --selector "$PART_OF_LABEL" >&2
}

cmd_namespace_reset() {
  confirm_deletion "This will permanently delete all projects, the state volume and the env and plugin secrets of namespace $namespace"
  remove_user_data
  log "The registry and the settings remain"
}

cmd_namespace_destroy() {
  confirm_deletion "This will permanently delete all projects, the state volume, the secrets, the registry, the cluster access and the settings of namespace $namespace"
  remove_user_data
  remove_infrastructure
}
