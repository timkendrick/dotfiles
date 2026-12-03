# shellcheck shell=bash
# Project Deployments, helper pods, the state volume, and SSH access to the project containers

project_resource() {
  echo "$PROJECT_PREFIX$1"
}

project_secret() {
  echo "$PROJECT_PREFIX$1-secrets"
}

project_ssh_identity_secret() {
  echo "$PROJECT_PREFIX$1-ssh-identity"
}

project_ssh_authorized_keys_secret() {
  echo "$PROJECT_PREFIX$1-ssh-authorized-keys"
}

project_helper_pod() {
  echo "$PROJECT_PREFIX$1-helper"
}

project_ssh_service() {
  echo "$PROJECT_PREFIX$1-ssh"
}

# Print the path of the project root in the project container
project_root() {
  echo "$(user_home)/projects/$1"
}

# Print kubectl arguments that select the current side, as shell words for a cleanup command
quoted_kubectl_command() {
  local words="kubectl" arg
  for arg in ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace"; do
    words+=" $(shell_quote "$arg")"
  done
  echo "$words"
}

# ---------------------------------------------------------------------------
# Shared namespace resources
# ---------------------------------------------------------------------------

ensure_state_volume() {
  resource_exists persistentvolumeclaim "$STATE_PVC" && return 0
  log "Creating the state volume $STATE_PVC"
  jq --null-input --arg name "$STATE_PVC" --arg size "$STATE_PVC_SIZE" '{
    apiVersion: "v1",
    kind: "PersistentVolumeClaim",
    metadata: {name: $name, labels: {"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": "state"}},
    spec: {accessModes: ["ReadWriteOnce"], resources: {requests: {storage: $size}}}
  }' | kube apply --filename - >/dev/null
}

# ---------------------------------------------------------------------------
# Pod specs
# ---------------------------------------------------------------------------

# Print the names of the secrets that a project container mounts as env var directories, one per line
# Usage: project_env_secrets <name> [<definition>]
# The definition defaults to the stored project definition.
project_env_secrets() {
  local name="$1"
  local definition="${2:-$(project_definition "$name")}"
  local config_secrets
  config_secrets="$(jq --raw-output '.secrets // [] | .[]' <<<"$definition")"
  {
    echo "$DEFAULT_ENV_SECRET"
    local secret
    for secret in $(mounted_env_secrets); do
      echo "$secret"
    done
    project_secret "$name"
    [[ -z "$config_secrets" ]] || printf '%s\n' "$config_secrets"
  } | awk '!seen[$0]++'
}

# Exit with an error if a project state directory is also a persisted directory of the namespace
# state, because both mount at ~/.local/state/<name>
# Usage: check_project_state_names <project-state-names-json> <namespace-state-dir>...
check_project_state_names() {
  local project_state_names="$1"
  shift
  local dir
  for dir in "$@"; do
    if jq --exit-status --arg dir "$dir" 'index($dir) != null' <<<"$project_state_names" >/dev/null; then
      die "state: $dir is a namespace state directory (config/dev/state/$dir): remove it from the project config or from the namespace state config"
    fi
  done
}

# Print the pod spec of a project as JSON
# Usage: project_pod_spec <name> workspace|helper [<definition>] [<project-state-names>]
# The definition and the JSON list of project state names default to the stored project config. The
# workspace variant has the sidecar of the engine in the namespace settings. The helper variant has
# no engine sidecar, no cache volume and no namespace state volume. It registers the dotfiles
# configuration, and then waits.
project_pod_spec() {
  local name="$1"
  local variant="$2"
  local definition="${3:-$(project_definition "$name")}"
  local project_state_names="${4:-$(project_state_names "$name")}"
  local home root
  home="$(user_home)"
  root="$(project_root "$name")"
  local namespace_state_dirs=() state_dirs=()
  local dir
  for dir in $(persisted_state_dirs); do
    namespace_state_dirs+=("$dir")
  done
  check_project_state_names "$project_state_names" ${namespace_state_dirs[@]+"${namespace_state_dirs[@]}"}
  local engine="" kube_context=""
  if [[ "$variant" == workspace ]]; then
    state_dirs=(${namespace_state_dirs[@]+"${namespace_state_dirs[@]}"})
    engine="$(setting engine)"
    case "$engine" in
      buildkit|docker|host) ;;
      *) die "namespace $namespace has an unknown engine: '$engine'" ;;
    esac
    local access
    access="$(setting cluster-access)"
    case "$access" in
      none) ;;
      namespace|cluster) kube_context="$(setting context-name)" ;;
      *) die "namespace $namespace has an unknown cluster access: '$access'" ;;
    esac
  fi
  yq --output-format=json '.spec.template.spec' "$K8S_BASE_PATH/project/deployment.yaml" | jq \
    --arg variant "$variant" \
    --arg engine "$engine" \
    --arg kube_context "$kube_context" \
    --arg service_account "$PROJECT_SERVICE_ACCOUNT" \
    --arg buildkitd_config "$(buildkitd_config)" \
    --arg name "$name" \
    --arg home "$home" \
    --arg root "$root" \
    --arg image "$(dev_image)" \
    --arg pull_policy "$(dev_image_pull_policy)" \
    --argjson registry "$(if uses_node_image_store; then echo false; else echo true; fi)" \
    --arg node "$(setting node)" \
    --arg node_label "$NODE_HOSTNAME_LABEL" \
    --arg push_host "$(registry_push_host)" \
    --arg pull_host "$(registry_pull_host)" \
    --arg claim "$(project_resource "$name")" \
    --arg volume_mount "$PROJECT_VOLUME_MOUNT" \
    --arg files_subpath "$PROJECT_FILES_SUBPATH" \
    --arg state_subpath "$PROJECT_STATE_SUBPATH" \
    --argjson project_state_names "$project_state_names" \
    --arg ssh_identity_secret "$(project_ssh_identity_secret "$name")" \
    --arg ssh_authorized_keys_secret "$(project_ssh_authorized_keys_secret "$name")" \
    --arg state_claim "$STATE_PVC" \
    --arg env_mount_dir "$ENV_MOUNT_DIR" \
    --arg helper_ready "/tmp/dev-helper-ready" \
    --arg entrypoint "$IMAGE_DOTFILES_PATH/container/entrypoint" \
    --arg hook "$IMAGE_DOTFILES_PATH/container/hook" \
    --argjson definition "$definition" \
    --argjson state_dirs "$(printf '%s\n' ${state_dirs[@]+"${state_dirs[@]}"} | lines_to_json)" \
    --argjson secrets "$(project_env_secrets "$name" "$definition" | lines_to_json)" \
    '
    def expand_home: if . == "~" then $home elif startswith("~/") then $home + .[1:] else . end;
    def expand_placeholders: split("${PROJECT_DIR}") | join($root) | split("${PROJECT_NAME}") | join($name);
    def engine_parts: {
      buildkit: {containers: ["buildkitd"], volumes: ["buildkit-state"], env: ["DEV_BUILDKIT_ADDR", "BUILDX_BUILDER"]},
      docker: {containers: ["dockerd"], volumes: ["docker-socket", "docker-state"], env: ["DOCKER_HOST"]},
      host: {
        containers: ["docker-proxy"],
        volumes: ["docker-socket", "node-docker-socket"],
        env: ["DOCKER_HOST", "DEV_NODE_IP", "DEV_POD_UID"]
      }
    };
    def without($names): map(select(.name as $name | $names | index($name) | not));
    def set_env($name; $value): .env |= map(if .name == $name then .value = $value else . end);
    ({name: "project", mountPath: $root, subPath: $files_subpath}) as $root_mount
    | ($variant == "workspace") as $workspace
    | (engine_parts[$engine] // {containers: [], volumes: [], env: []}) as $active
    | (engine_parts | to_entries | map(select(.key != $engine) | .value)) as $unused_engines
    | (($unused_engines | map(.volumes[])) - $active.volumes) as $unused_volumes
    | .containers |= without(($unused_engines | map(.containers[])) - $active.containers)
    | .volumes |= without($unused_volumes)
    | .containers[0].env |= without(($unused_engines | map(.env[])) - $active.env)
    | .containers[0].volumeMounts |= without($unused_volumes)
    | .containers[0] |= set_env("DEV_CONTAINER_ENGINE"; $engine)
    | .containers |= map(
        if .name == "buildkitd" then set_env("BUILDKITD_CONFIG"; $buildkitd_config)
        elif .name == "dockerd" then
          set_env("DEV_PROJECT_ROOT"; $root)
          | set_env("DEV_REGISTRY_PUSH"; $push_host)
          | .volumeMounts += [$root_mount]
        elif .name == "docker-proxy" then
          set_env("DEV_PROJECT_ROOT"; $root)
          | .volumeMounts += [$root_mount + {readOnly: true}]
        else . end
      )
    | ($secrets | to_entries | map({index: .key, secret: .value})) as $env_secrets
    | .containers[0] |= (
        [.env[] | select(.name == "DEV_STARTUP_ENV_DIR") | .value] as $startup_env_dirs
        | set_env("DEV_ENV_DIRS"; ($env_secrets | map($env_mount_dir + "/" + .secret)) + $startup_env_dirs | join(":"))
      )
    | .nodeSelector = {($node_label): $node}
    | .initContainers[0].image = $image
    | .initContainers[0].imagePullPolicy = $pull_policy
    | .initContainers[0].command += (
        [$volume_mount + "/" + $files_subpath]
        + ($project_state_names | map($volume_mount + "/" + $state_subpath + "/" + .))
      )
    | .initContainers[0].volumeMounts = [{name: "project", mountPath: $volume_mount}]
    | if $workspace then
        .initContainers[0].command += ([$home + "/.cache", "/mnt/dev-state"] + ($state_dirs | map("/mnt/dev-state/" + .)))
        | .initContainers[0].volumeMounts += [
            {name: "cache", mountPath: ($home + "/.cache")},
            {name: "state", mountPath: "/mnt/dev-state"}
          ]
      else . end
    | .containers[0].image = $image
    | .containers[0].imagePullPolicy = $pull_policy
    | .containers[0].env += (
        if $registry then
          [{name: "DEV_REGISTRY_PUSH", value: $push_host}, {name: "DEV_REGISTRY_PULL", value: $pull_host}]
        else [] end
      )
      + [
        {name: "DEV_PROJECT", value: $name},
        {name: "DEV_PROJECT_ROOT", value: $root}
      ]
      + (($definition.env // {}) | to_entries | map({name: .key, value: (.value | expand_placeholders | expand_home)}))
    | .containers[0].volumeMounts += [$root_mount]
      + ($project_state_names | map({
          name: "project",
          mountPath: ($home + "/.local/state/" + .),
          subPath: ($state_subpath + "/" + .)
        }))
      + ($env_secrets | map({name: "env-\(.index)", mountPath: ($env_mount_dir + "/" + .secret), readOnly: true}))
    | .volumes |= map(
        if .name == "ssh-identity" then .secret.secretName = $ssh_identity_secret
        elif .name == "ssh-authorized-keys" then .secret.secretName = $ssh_authorized_keys_secret
        else . end
      )
    | .volumes += [{name: "project", persistentVolumeClaim: {claimName: $claim}}]
      + ($env_secrets | map({name: "env-\(.index)", secret: {secretName: .secret, optional: true}}))
    | ($definition.hooks.startup // "") as $startup_hook
    | ($definition.hooks.shutdown // "") as $shutdown_hook
    | if $workspace then
        .serviceAccountName = $service_account
        | .containers[0].volumeMounts += [{name: "cache", mountPath: ($home + "/.cache")}]
          + ($state_dirs | map({name: "state", mountPath: ($home + "/.local/state/" + .), subPath: .}))
        | .volumes += [{name: "state", persistentVolumeClaim: {claimName: $state_claim}}]
        | .containers[0].env += (
            [
              {name: "DEV_HOOK_STARTUP", value: $startup_hook},
              {name: "DEV_HOOK_SHUTDOWN", value: $shutdown_hook},
              {name: "DEV_KUBE_CONTEXT", value: $kube_context}
            ]
            | map(select(.value != ""))
          )
        | if $shutdown_hook != "" then
            .containers[0].lifecycle = {
              preStop: {exec: {command: ["bash", "-c", ($hook + " shutdown stop >/proc/1/fd/1 2>&1")]}}
            }
          else . end
      else
        .volumes |= without(["cache"])
        | .containers[0].env |= without(["DEV_CONTAINER_ENGINE"])
        | .containers[0].command = ["bash", "-c", ($entrypoint + " --setup-only && touch " + $helper_ready + " && exec sleep infinity")]
        | .containers[0].readinessProbe = {exec: {command: ["test", "-f", $helper_ready]}, periodSeconds: 2}
        | del(.containers[0].ports)
        | .restartPolicy = "Never"
        | .terminationGracePeriodSeconds = 0
      end
    | {spec: .}
    '
}

# Print the labels of the pods of a project as JSON
project_pod_labels() {
  local name="$1"
  local component="$2"
  jq --null-input --arg name "$name" --arg component "$component" --arg project_label "$PROJECT_LABEL" \
    '{"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": $component, ($project_label): $name}'
}

# Print the Deployment of a project as JSON
# Usage: project_deployment <name> <replicas> [<definition>] [<project-state-names>]
# The definition and the JSON list of project state names default to the stored project config.
project_deployment() {
  local name="$1"
  local replicas="$2"
  local definition="${3:-$(project_definition "$name")}"
  local project_state_names="${4:-$(project_state_names "$name")}"
  project_pod_spec "$name" workspace "$definition" "$project_state_names" | jq \
    --arg name "$(project_resource "$name")" \
    --argjson replicas "$replicas" \
    --argjson labels "$(project_pod_labels "$name" workspace)" \
    '{
      apiVersion: "apps/v1",
      kind: "Deployment",
      metadata: {name: $name, labels: $labels},
      spec: {
        replicas: $replicas,
        strategy: {type: "Recreate"},
        selector: {matchLabels: $labels},
        template: {
          metadata: {labels: $labels},
          spec: .spec
        }
      }
    }'
}

# Print the number of replicas of the Deployment of a project, or nothing if it does not exist
project_replicas() {
  kube get deployment "$(project_resource "$1")" --output 'jsonpath={.spec.replicas}' 2>/dev/null || true
}

# Return 0 if the project container runs: the Deployment has a replica, or a project container pod exists
project_running() {
  local name="$1"
  local replicas
  replicas="$(project_replicas "$name")"
  [[ -n "$replicas" && "$replicas" != 0 ]] && return 0
  [[ -n "$(kube get pods --selector "$PROJECT_LABEL=$name,app.kubernetes.io/component=workspace" --output name 2>/dev/null)" ]]
}

# Create or update the Deployment of a project
apply_project_deployment() {
  local name="$1"
  local replicas="$2"
  require_image
  require_project_ssh_identity "$name"
  ensure_state_volume
  refresh_ca_certs
  project_deployment "$name" "$replicas" | kube apply --filename - >/dev/null
}

# Log the commands that restart running project containers
# Usage: log_restart_commands <message> [<name>...]
log_restart_commands() {
  local message="$1"
  shift
  [[ $# -gt 0 ]] || return 0
  log "$message"
  local name
  for name in "$@"; do
    log "  dev project restart --project $name$(global_options_hint)"
  done
}

# Return 0 if a Deployment with a project definition and project state names replaces the running
# container of a project
# The check compares the pod template of the Deployment with the result of a server-side dry run.
# Usage: deployment_change_restarts <name> <definition> <project-state-names>
deployment_change_restarts() {
  local name="$1"
  local definition="$2"
  local project_state_names="$3"
  project_running "$name" || return 1
  local replicas live planned
  replicas="$(project_replicas "$name")"
  [[ -n "$replicas" && "$replicas" != 0 ]] || return 1
  live="$(kube get deployment "$(project_resource "$name")" --output json | jq --sort-keys '.spec.template')"
  planned="$(project_deployment "$name" "$replicas" "$definition" "$project_state_names" \
    | kube apply --dry-run=server --filename - --output json | jq --sort-keys '.spec.template')"
  [[ "$live" != "$planned" ]]
}

# Regenerate the Deployment of a project if it exists, with its current number of replicas
# A running container restarts with the new config. A stopped container stays stopped.
# A replaced container runs its shutdown hook, and the new container runs its startup hook.
regenerate_project_deployment() {
  local name="$1"
  local replicas
  replicas="$(project_replicas "$name")"
  [[ -n "$replicas" ]] || return 0
  log "Updating the Deployment of project $name"
  if ! deployment_change_restarts "$name" "$(project_definition "$name")" "$(project_state_names "$name")"; then
    apply_project_deployment "$name" "$replicas"
    return
  fi
  log "Restarting the project container of $name"
  with_shutdown_hook_output "$name" apply_project_deployment "$name" "$replicas"
  wait_for_project_startup "$name"
}

# Print the names of the projects that have a Deployment, one per line
deployed_projects() {
  kube get deployments --selector "$PROJECT_LABEL" \
    --output "jsonpath={range .items[*]}{.metadata.labels.dev\.project}{\"\\n\"}{end}"
}

# Print the names of the running projects, one per line
running_projects() {
  local name
  for name in $(deployed_projects); do
    if project_running "$name"; then
      echo "$name"
    fi
  done
}

regenerate_all_project_deployments() {
  local name
  for name in $(deployed_projects); do
    regenerate_project_deployment "$name"
  done
}

wait_for_project_container() {
  local name="$1"
  log "Waiting for the project container of $name"
  wait_unless_image_missing "$PROJECT_LABEL=$name,app.kubernetes.io/component=workspace" \
    kube rollout status "deployment/$(project_resource "$name")" --timeout=10m >&2
}

# Print the name of the running project container pod of a project that has a shutdown hook, or nothing
shutdown_hook_pod() {
  local name="$1"
  kube get pods --selector "$PROJECT_LABEL=$name,app.kubernetes.io/component=workspace" --output json 2>/dev/null \
    | jq --raw-output '
      [.items[]
        | select(.metadata.deletionTimestamp == null)
        | select(any(.spec.containers[]; .name == "dev" and .lifecycle.preStop != null))
        | .metadata.name] | first // empty
    '
}

# Run a command that stops or replaces the project container, and print the output of the shutdown
# hook of the old container until the cluster deletes its pod
# The preStop hook writes its output to the container log.
# Usage: with_shutdown_hook_output <name> <command> [<argument>...]
with_shutdown_hook_output() {
  local name="$1"
  shift
  local pod
  pod="$(shutdown_hook_pod "$name")"
  if [[ -z "$pod" ]]; then
    "$@"
    return
  fi
  # The clock of the container avoids a skew between the local clock and the clock of the node
  local since range=(--tail=0)
  since="$(kube exec "$pod" --container dev -- date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || since=""
  [[ -z "$since" ]] || range=("--since-time=$since")
  log "Running the shutdown hook of $name"
  (kube logs --follow "${range[@]}" "$pod" --container dev 2>/dev/null | indent_tool_output >&2) &
  log_follower_pid=$!
  add_cleanup stop_log_follower
  "$@"
  kube wait --for=delete "pod/$pod" --timeout=5m >/dev/null 2>&1 || true
  stop_log_follower
}

# Stop the process that with_shutdown_hook_output starts to follow a container log
# The log stream ends when the container stops, so the process usually exits by itself.
stop_log_follower() {
  [[ -n "$log_follower_pid" ]] || return 0
  local attempt
  for ((attempt = 0; attempt < 10; attempt++)); do
    kill -0 "$log_follower_pid" 2>/dev/null || break
    sleep 0.5
  done
  pkill -P "$log_follower_pid" 2>/dev/null || true
  kill "$log_follower_pid" 2>/dev/null || true
  wait "$log_follower_pid" 2>/dev/null || true
  log_follower_pid=""
}

# Wait for a project container that starts, and log warnings about the startup hook and about the
# state that the next restart loses
wait_for_project_startup() {
  local name="$1"
  wait_for_project_container "$name"
  report_startup_hook "$name"
  warn_unpersisted_host_key
}

# Log a warning if the startup hook of the running project container failed
# The startup hook records its exit status in a file. Without a startup hook, the file does not exist.
report_startup_hook() {
  local name="$1"
  local status
  status="$(startup_hook_status "$name")"
  [[ -n "$status" && "$status" != 0 ]] || return 0
  warn "the startup hook of $name failed with exit status $status. Print its output with:"
  log "  dev project logs --project $name$(global_options_hint)"
}

# Print the exit status of the startup hook of the running project container, or nothing if it has
# no startup hook or the hook still runs
startup_hook_status() {
  kube exec "deployment/$(project_resource "$1")" --container dev -- \
    cat "$STARTUP_HOOK_STATUS_FILE" 2>/dev/null || true
}

# Print the reasons why containers of pods wait, one per line
# Usage: pod_waiting_reasons <pod> | --selector <selector>
pod_waiting_reasons() {
  kube get pods "$@" --output json 2>/dev/null | jq --raw-output '
    (.items // [.])[]
    | (.status.initContainerStatuses // []) + (.status.containerStatuses // [])
    | .[].state.waiting.reason // empty
  '
}

# Run a command that waits for pods, and exit with an error if a pod misses the dev image
# With pull policy Never, a pod waits forever for an image that the node does not have.
# Usage: wait_unless_image_missing <pod>|<selector> <command>...
wait_unless_image_missing() {
  local pods=("$1")
  shift
  [[ "${pods[0]}" != *=* ]] || pods=(--selector "${pods[0]}")
  "$@" &
  local pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if pod_waiting_reasons "${pods[@]}" | grep -qxF ErrImageNeverPull; then
      # A shell function runs in a subshell, whose child processes outlive it
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      die "node $(setting node) does not have the image $(dev_image): run \"dev image build\""
    fi
    sleep 2
  done
  wait "$pid"
}

# ---------------------------------------------------------------------------
# Helper pods
# ---------------------------------------------------------------------------

# Create a pod from a spec, wait until it is ready, and delete it when the command exits
# Usage: run_helper_pod <name> <labels-json> <spec-json>
run_helper_pod() {
  local pod="$1"
  local labels="$2"
  local spec="$3"
  kube delete pod "$pod" --ignore-not-found --wait >/dev/null
  add_cleanup "$(quoted_kubectl_command) delete pod $(shell_quote "$pod") --ignore-not-found --wait=false >/dev/null 2>&1"
  jq --null-input --arg name "$pod" --argjson labels "$labels" --argjson spec "$spec" \
    '{apiVersion: "v1", kind: "Pod", metadata: {name: $name, labels: $labels}, spec: $spec}' \
    | kube apply --filename - >/dev/null
  log "Waiting for the helper pod $pod on $(current_side)"
  if ! wait_unless_image_missing "$pod" kube wait --for=condition=Ready "pod/$pod" --timeout=10m >/dev/null; then
    kube logs "pod/$pod" --all-containers --tail=20 >&2 || true
    die "the helper pod $pod did not start"
  fi
}

# Start the helper pod of a stopped project, and print its name
start_project_helper() {
  local name="$1"
  require_image
  require_project_ssh_identity "$name"
  refresh_ca_certs
  local pod
  pod="$(project_helper_pod "$name")"
  run_helper_pod "$pod" "$(project_pod_labels "$name" helper)" "$(project_pod_spec "$name" helper | jq '.spec')"
}

# Start the helper pod that mounts the whole state volume at $STATE_HELPER_MOUNT
start_state_helper() {
  require_image
  ensure_state_volume
  local spec
  spec="$(jq --null-input \
    --arg image "$(dev_image)" \
    --arg pull_policy "$(dev_image_pull_policy)" \
    --arg node "$(setting node)" \
    --arg node_label "$NODE_HOSTNAME_LABEL" \
    --arg claim "$STATE_PVC" \
    --arg mount "$STATE_HELPER_MOUNT" \
    '{
      nodeSelector: {($node_label): $node},
      restartPolicy: "Never",
      terminationGracePeriodSeconds: 0,
      initContainers: [{
        name: "prepare-volumes",
        image: $image,
        imagePullPolicy: $pull_policy,
        securityContext: {runAsUser: 0},
        command: ["sh", "-c", "chown \"$(stat -c %u:%g /opt/dotfiles)\" \"$1\"", "prepare-volumes", $mount],
        volumeMounts: [{name: "state", mountPath: $mount}]
      }],
      containers: [{
        name: "dev",
        image: $image,
        imagePullPolicy: $pull_policy,
        command: ["sleep", "infinity"],
        volumeMounts: [{name: "state", mountPath: $mount}]
      }],
      volumes: [{name: "state", persistentVolumeClaim: {claimName: $claim}}]
    }')"
  run_helper_pod "$STATE_HELPER_POD" '{"app.kubernetes.io/part-of": "dev", "app.kubernetes.io/component": "helper"}' "$spec"
}

# ---------------------------------------------------------------------------
# SSH access
# ---------------------------------------------------------------------------

apply_project_ssh_service() {
  local name="$1"
  local port service
  port="$(setting "ssh-port.$name")"
  service="$(project_ssh_service "$name")"
  if [[ -z "$port" || "$port" == 0 ]]; then
    kube delete service "$service" --ignore-not-found >/dev/null
    return
  fi
  jq --null-input \
    --arg name "$service" \
    --argjson port "$port" \
    --argjson target "$SSHD_PORT" \
    --argjson labels "$(project_pod_labels "$name" workspace)" \
    '{
      apiVersion: "v1",
      kind: "Service",
      metadata: {name: $name, labels: $labels},
      spec: {type: "LoadBalancer", selector: $labels, ports: [{name: "ssh", port: $port, targetPort: $target}]}
    }' | kube apply --filename - >/dev/null
  log "SSH server of $name exposed on port $port of the cluster load balancer"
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
  echo "$1.$namespace.$(dns_label "$(resolve_context)").k8s"
}

register_ssh_host() {
  local name="$1"
  local alias proxy_command kubectl_path kubeconfig_value context_name
  alias="$(ssh_host_alias "$name")"
  context_name="$(resolve_context)"
  kubectl_path="$(version_independent_path "$(command -v kubectl)")"
  kubeconfig_value="$(resolve_kubeconfig)"
  proxy_command="env"
  if [[ -n "$kubeconfig_value" ]]; then
    proxy_command+=" KUBECONFIG=$(shell_quote "$kubeconfig_value")"
  fi
  proxy_command+=" DEV_KUBECTL=$(shell_quote "$kubectl_path")"
  proxy_command+=" $(shell_quote "$DEV_SCRIPT_PATH") project proxy --project $(shell_quote "$name")"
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

unregister_ssh_host() {
  local alias
  alias="$(ssh_host_alias "$1")"
  if "$DOTFILES_PATH/bin/ssh-hosts" list | cut -f1 | grep -qxF "$alias"; then
    "$DOTFILES_PATH/bin/ssh-hosts" remove "$alias"
  fi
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
