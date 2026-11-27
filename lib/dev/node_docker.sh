# shellcheck shell=bash
# The node's Docker daemon, which stores the dev image of engine "host"

# Address of the node's Docker daemon through the relay pod, once open_node_docker opened it
node_docker_host=""

# Print the spec of the relay pod as JSON
docker_relay_pod_spec() {
  local image
  image="$(yq '.spec.template.spec.containers[] | select(.name == "docker-proxy") | .image' \
    "$K8S_BASE_PATH/project/deployment.yaml")"
  yq --output-format=json '.spec' "$K8S_BASE_PATH/docker-relay/pod.yaml" | jq \
    --arg image "$image" \
    --arg node "$(setting node)" \
    --arg node_label "$NODE_HOSTNAME_LABEL" \
    --argjson port "$DOCKER_RELAY_PORT" \
    '.nodeSelector = {($node_label): $node}
    | .containers[0].image = $image
    | .containers[0].args[0] |= sub("<port>"; ($port | tostring))'
}

# Start the relay pod and forward a local port to it, until the command exits
open_node_docker() {
  [[ -z "$node_docker_host" ]] || return 0
  run_helper_pod "$DOCKER_RELAY_POD" '{"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": "helper"}' \
    "$(docker_relay_pod_spec)"
  start_port_forward "pod/$DOCKER_RELAY_POD" "$DOCKER_RELAY_PORT" "the Docker daemon of node $(setting node)" \
    || die "cannot reach the Docker daemon of node $(setting node)"
  add_cleanup stop_port_forward
  node_docker_host="tcp://127.0.0.1:$forward_port"
}

# Run a Docker CLI command against the node's Docker daemon
node_docker() {
  env -u DOCKER_CONTEXT DOCKER_HOST="$node_docker_host" docker "$@"
}

# Print the tags of the dev images of the namespace in the node's Docker daemon
node_image_tags() {
  node_docker image ls --format '{{.Tag}}' "$(node_image_repository)" | grep -vxF '<none>' || true
}

# Remove dev images of the namespace from the node's Docker daemon
# Usage: remove_node_images <tag>...
# Returns 1 if the daemon refuses to remove an image, e.g. because a container uses it.
remove_node_images() {
  local tag status=0
  for tag in "$@"; do
    log "Removing $(node_image_repository):$tag from node $(setting node)"
    if ! node_docker image rm "$(node_image_repository):$tag" >/dev/null; then
      log "Warning: cannot remove $(node_image_repository):$tag"
      status=1
    fi
  done
  return "$status"
}

# Remove all dev images of the namespace from the node's Docker daemon
remove_all_node_images() {
  open_node_docker
  local tags=() tag
  while IFS= read -r tag; do
    [[ -n "$tag" ]] && tags+=("$tag")
  done < <(node_image_tags)
  [[ ${#tags[@]} -eq 0 ]] || remove_node_images "${tags[@]}"
}

# Remove the dev images of the namespace from the node's Docker daemon, except the kept tags
# Returns 1 if a step fails.
prune_node_images() {
  local kept
  if ! kept="$(kept_image_tags)"; then
    log "Warning: cannot read the image tags of the project containers"
    return 1
  fi
  open_node_docker
  local removed=() tag
  while IFS= read -r tag; do
    [[ -n "$tag" ]] && removed+=("$tag")
  done < <(unkept_tags "$kept" "$(node_image_tags)")
  if [[ ${#removed[@]} -eq 0 ]]; then
    log "Node $(setting node) has no other dev images of namespace $namespace"
    return 0
  fi
  if [[ "$opt_dry_run" == true ]]; then
    for tag in "${removed[@]}"; do
      log "Would remove $(node_image_repository):$tag from node $(setting node)"
    done
    return 0
  fi
  remove_node_images "${removed[@]}"
}
