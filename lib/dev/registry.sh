# shellcheck shell=bash
# Manifests and the image registry

# Write a kustomize overlay that applies the stored settings to the base manifests
# Usage: write_overlay <dir> <component>...
write_overlay() {
  local dir="$1"
  shift
  local node port
  node="$(json_string "$(setting node)")"
  port="$(setting registry-port)"
  cp -R "$K8S_BASE_PATH" "$dir/base"
  {
    echo "apiVersion: kustomize.config.k8s.io/v1beta1"
    echo "kind: Kustomization"
    echo "namespace: $(json_string "$namespace")"
    echo "resources:"
    local component
    for component in "$@"; do
      echo "  - base/$component"
    done
    echo "patches:"
    echo "  - target: {kind: Deployment, name: registry}"
    echo "    patch: |-"
    echo "      - {op: add, path: /spec/template/spec/nodeSelector, value: {$NODE_HOSTNAME_LABEL: $node}}"
    echo "      - {op: replace, path: /spec/template/spec/containers/0/env/0/value, value: \":$port\"}"
    echo "      - {op: replace, path: /spec/template/spec/containers/0/readinessProbe/httpGet/port, value: $port}"
    echo "  - target: {kind: Service, name: registry}"
    echo "    patch: |-"
    echo "      - {op: replace, path: /spec/ports/0/port, value: $port}"
    echo "      - {op: replace, path: /spec/ports/0/targetPort, value: $port}"
  } >"$dir/kustomization.yaml"
}

# Write a BuildKit configuration that pushes to the registry over plain HTTP
# Build steps resolve names with at least one dot as absolute names first (see the dev pod dnsConfig).
write_buildkitd_config() {
  local path="$1"
  {
    echo "[dns]"
    echo "  options = [\"ndots:1\"]"
    echo
    echo "[registry.\"$(registry_push_host)\"]"
    echo "  http = true"
  } >"$path"
}

# Apply the manifests of the given components with the stored settings
apply_components() {
  local dir
  dir="$(mktemp -d)"
  write_overlay "$dir" "$@"
  kubectl ${kube_args[@]+"${kube_args[@]}"} apply --kustomize "$dir" >&2
  rm -rf "$dir"
}

wait_for_registry() {
  log "Waiting for the registry"
  kube rollout status deployment/registry --timeout=5m >&2
}

# Print the image tags in the registry
registry_tags() {
  kube exec deployment/registry --container registry -- \
    wget -q -O - "http://localhost:$(setting registry-port)/v2/dev/tags/list" 2>/dev/null \
    | jq --raw-output '.tags // [] | .[]'
}

# Print the tags of the dev image that a prune keeps: the tag of the last build, and the tags that the
# project Deployments run (so that a restarted project container can pull its image)
kept_image_tags() {
  setting image-tag
  local images image
  images="$(kube get deployments --selector "$PROJECT_LABEL" \
    --output 'jsonpath={range .items[*]}{.spec.template.spec.containers[?(@.name=="dev")].image}{"\n"}{end}')" || return 1
  for image in $images; do
    echo "${image##*:}"
  done
}

# Forward a free local port to the registry. Sets registry_forward_pid and registry_forward_port.
start_registry_port_forward() {
  local output
  output="$(mktemp)"
  kube port-forward --address 127.0.0.1 deployment/registry ":$(setting registry-port)" </dev/null >"$output" 2>&1 &
  registry_forward_pid=$!
  registry_forward_port=""
  local _
  for _ in {1..100}; do
    registry_forward_port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$output" | head -n 1)"
    [[ -z "$registry_forward_port" ]] || break
    kill -0 "$registry_forward_pid" 2>/dev/null || break
    sleep 0.1
  done
  if [[ -z "$registry_forward_port" ]]; then
    log "Warning: cannot forward a port to the registry: $(tr '\n' ' ' <"$output")"
    rm -f "$output"
    stop_registry_port_forward
    return 1
  fi
  rm -f "$output"
}

stop_registry_port_forward() {
  [[ -n "$registry_forward_pid" ]] || return 0
  kill "$registry_forward_pid" 2>/dev/null || true
  wait "$registry_forward_pid" 2>/dev/null || true
  registry_forward_pid=""
}

# Remove tags of the dev image from the registry. The manifests stay until garbage collection.
delete_image_tags() {
  start_registry_port_forward || return 1
  local tag status=0
  for tag in "$@"; do
    log "Removing dev:$tag from the registry"
    if ! curl --fail --silent --show-error --request DELETE \
      "http://127.0.0.1:$registry_forward_port/v2/dev/manifests/$tag" >/dev/null; then
      log "Warning: cannot remove dev:$tag from the registry"
      status=1
    fi
  done
  stop_registry_port_forward
  return "$status"
}

# Delete the manifests that have no tag, and the layers that no manifest refers to
collect_registry_garbage() {
  local args=(--delete-untagged)
  [[ "$opt_dry_run" == false ]] || args+=(--dry-run)
  local output
  if ! output="$(kube exec deployment/registry --container registry -- \
    registry garbage-collect "${args[@]}" "$REGISTRY_CONFIG_PATH" 2>&1)"; then
    log "Warning: registry garbage collection failed:"
    printf '%s\n' "$output" | tail -n 5 >&2
    return 1
  fi
  local summary
  summary="$(printf '%s\n' "$output" | grep -E 'blobs marked' || true)"
  log "Registry garbage collection: ${summary:-done}"
}

# Remove all tags of the dev image except the kept tags, then free the space that they used
# Returns 1 if a step fails. The remaining steps still run.
prune_registry() {
  local kept tags
  if ! kept="$(kept_image_tags)"; then
    log "Warning: cannot read the image tags of the project containers"
    return 1
  fi
  if ! tags="$(registry_tags)"; then
    log "Warning: cannot list the tags in the registry"
    return 1
  fi
  local removed=() tag
  for tag in $tags; do
    if ! printf '%s\n' "$kept" | grep -qxF "$tag"; then
      removed+=("$tag")
    fi
  done
  local status=0
  if [[ ${#removed[@]} -eq 0 ]]; then
    log "The registry has no other tags of the dev image"
  elif [[ "$opt_dry_run" == true ]]; then
    for tag in "${removed[@]}"; do
      log "Would remove dev:$tag from the registry"
    done
  else
    delete_image_tags "${removed[@]}" || status=1
  fi
  collect_registry_garbage || status=1
  return "$status"
}


# Ensure that the registry runs, with the stored settings
ensure_registry() {
  apply_components registry
  wait_for_registry
}

cmd_registry_prune() {
  resource_exists deployment registry || die "namespace $namespace has no registry: run \"dev image build\" first"
  prune_registry || die "the registry prune failed"
}

cmd_registry_logs() {
  local args=(logs deployment/registry --container registry)
  [[ "$opt_follow" == true ]] && args+=(--follow)
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" "${args[@]}"
}
