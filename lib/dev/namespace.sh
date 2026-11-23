# shellcheck shell=bash
# Namespace status, reset and destroy

cmd_status() {
  echo "Namespace:      $namespace"
  echo "Node:           $(setting node)"
  echo "Registry:       push to $(registry_push_host), pull from $(registry_pull_host)"
  echo "Image tag:      $(setting image-tag)"
  echo "Env secrets:    $DEFAULT_ENV_SECRET $(mounted_env_secrets)"
  local plugins
  plugins="$(plugin_file_names | xargs)"
  echo "Plugins:        ${plugins:-(none)}"
  if resource_exists secret "$SSH_IDENTITY_SECRET"; then
    echo "SSH identity:   $SSH_IDENTITY_SECRET"
  else
    echo "SSH identity:   (none)"
  fi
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
  log "Deleting the registry, the SSH keys and the settings"
  kube delete deployment/registry service/registry --ignore-not-found --wait >&2
  kube delete secret "$SSH_AUTHORIZED_KEYS_SECRET" "$SSH_IDENTITY_SECRET" --ignore-not-found >&2
  kube delete configmap --selector "$PART_OF_LABEL" >&2
}

cmd_reset() {
  confirm_deletion "This will permanently delete all projects, the state volume and the env and plugin secrets of namespace $namespace"
  remove_user_data
  log "The registry, the settings and the SSH keys remain"
}

cmd_destroy() {
  confirm_deletion "This will permanently delete all projects, the state volume, the secrets, the registry and the settings of namespace $namespace"
  remove_user_data
  remove_infrastructure
}
