# shellcheck shell=bash
# Endpoints: the places where the pod script runs
# An endpoint is a pod (or Deployment) of a side, or a local directory in the tests. It has a root:
# the project root, or the mount path of the state volume.
# Format: "k8s US <kubeconfig> US <context> US <namespace> US <target> US <container> US <root>"
#     or: "local US <root>"

POD_SCRIPT_PATH="$LIB_PATH/pod.sh"
ENV_LOADER_PATH="$LIB_PATH/env_loader.sh"

pod_endpoint() {
  local target="$1"
  local container="$2"
  local root="$3"
  printf '%s' "k8s$US$kubeconfig$US$(resolve_context)$US$namespace$US$target$US$container$US$root"
}

local_endpoint() {
  printf '%s' "local$US$1"
}

endpoint_root() {
  printf '%s' "${1##*"$US"}"
}

# Print an endpoint with another root
endpoint_with_root() {
  printf '%s%s%s' "${1%"$US"*}" "$US" "$2"
}

# Print the endpoint of the project state directories in the pod of a project endpoint
project_state_endpoint() {
  endpoint_with_root "$1" "$(user_home)/.local/state"
}

# Print a short description of an endpoint for messages
endpoint_label() {
  local kind context endpoint_namespace
  IFS="$US" read -r kind _ context endpoint_namespace _ <<<"$1"
  if [[ "$kind" == local ]]; then
    echo "local:$(endpoint_root "$1")"
  else
    echo "$context/$endpoint_namespace"
  fi
}

# Print the pod script, with the env loader that its hooks use
pod_script() {
  cat "$ENV_LOADER_PATH" "$POD_SCRIPT_PATH"
}

# Run a pod script command on an endpoint
# Usage: endpoint_exec [--stdin] <endpoint> <command> [<argument>...]
endpoint_exec() {
  local stdin=false
  if [[ "$1" == --stdin ]]; then
    stdin=true
    shift
  fi
  local endpoint="$1"
  shift
  local kind endpoint_kubeconfig endpoint_context endpoint_namespace target container
  IFS="$US" read -r kind endpoint_kubeconfig endpoint_context endpoint_namespace target container _ <<<"$endpoint"
  if [[ "$kind" == local ]]; then
    if [[ "$stdin" == true ]]; then
      DEV_ADAPTERS_PATH="$ADAPTERS_PATH" bash -c "$(pod_script)" dev-pod "$@"
    else
      DEV_ADAPTERS_PATH="$ADAPTERS_PATH" bash -c "$(pod_script)" dev-pod "$@" </dev/null
    fi
    return
  fi
  local args=()
  [[ -z "$endpoint_kubeconfig" ]] || args+=(--kubeconfig "$endpoint_kubeconfig")
  args+=(--context "$endpoint_context" --namespace "$endpoint_namespace" exec)
  [[ "$stdin" == false ]] || args+=(--stdin)
  args+=("$target" --container "$container" -- bash -c "$(pod_script)" dev-pod "$@")
  if [[ "$stdin" == true ]]; then
    kubectl "${args[@]}"
  else
    kubectl "${args[@]}" </dev/null
  fi
}

# Set a variable to an endpoint for a project on the current side: the project container if it runs,
# and a new helper pod otherwise
# Usage: open_project_endpoint <name> <variable>
open_project_endpoint() {
  local name="$1"
  local variable="$2"
  local opened
  if project_running "$name"; then
    opened="$(pod_endpoint "deployment/$(project_resource "$name")" dev "$(project_root "$name")")"
  else
    start_project_helper "$name"
    opened="$(pod_endpoint "$(project_helper_pod "$name")" dev "$(project_root "$name")")"
  fi
  printf -v "$variable" '%s' "$opened"
}

# Set a variable to an endpoint for a project on the current side, which must be stopped
open_stopped_project_endpoint() {
  local name="$1"
  local variable="$2"
  ! project_running "$name" \
    || die "the project container of $name on $(current_side) is running: stop it with \"dev project stop --project $name\""
  start_project_helper "$name"
  printf -v "$variable" '%s' "$(pod_endpoint "$(project_helper_pod "$name")" dev "$(project_root "$name")")"
}

# Set a variable to an endpoint for the state volume of the current side
open_state_endpoint() {
  local variable="$1"
  start_state_helper
  printf -v "$variable" '%s' "$(pod_endpoint "$STATE_HELPER_POD" dev "$STATE_HELPER_MOUNT")"
}
