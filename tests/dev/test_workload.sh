# shellcheck shell=bash
# Tests of the generated pod specs

# Replace the cluster queries of project_pod_spec with fixed values
# Usage: stub_pod_spec_inputs <project-definition-json> [<engine>] [<project-state-names-json>]
# shellcheck disable=SC2034,SC2329
stub_pod_spec_inputs() {
  stub_definition="$1"
  stub_engine="${2:-buildkit}"
  stub_state_names="${3:-[]}"
  stub_access=none
  work_dir=""
  namespace=ns
  setting() {
    case "$1" in
      engine) echo "$stub_engine" ;;
      cluster-access) echo "$stub_access" ;;
      context-name) echo ctx ;;
      image-tag) echo t1 ;;
      username) echo tk ;;
      node) echo node-1 ;;
      *) echo "" ;;
    esac
  }
  project_definition() { echo "$stub_definition"; }
  project_state_names() { echo "$stub_state_names"; }
  mounted_env_secrets() { :; }
  persisted_state_dirs() { echo zsh; }
  registry_push_host() { echo push.example; }
  registry_pull_host() { echo pull.example; }
}

test_workload_env_placeholders() {
  # shellcheck disable=SC2016
  stub_pod_spec_inputs '{"env": {
    "SESSIONS": "${PROJECT_DIR}/.pi/agent/sessions",
    "LABEL": "${PROJECT_NAME}-${PROJECT_NAME}",
    "CACHE": "~/cache",
    "OTHER": "${HOME}/x"
  }}'
  local variant env
  for variant in workspace helper; do
    env="$(project_pod_spec grfn "$variant" | jq --compact-output '.spec.containers[0].env | map({(.name): .value}) | add')"
    assert_eq "/Users/tk/projects/grfn/.pi/agent/sessions" "$(jq --raw-output '.SESSIONS' <<<"$env")"
    assert_eq "grfn-grfn" "$(jq --raw-output '.LABEL' <<<"$env")"
    assert_eq "/Users/tk/cache" "$(jq --raw-output '.CACHE' <<<"$env")"
    # shellcheck disable=SC2016
    assert_eq '${HOME}/x' "$(jq --raw-output '.OTHER' <<<"$env")"
  done
}

test_workload_env_dirs() {
  stub_pod_spec_inputs '{"secrets": ["extra"]}'
  # shellcheck disable=SC2329
  mounted_env_secrets() { echo mounted; }
  local variant env
  for variant in workspace helper; do
    env="$(project_pod_spec grfn "$variant" | jq --compact-output '.spec.containers[0].env')"
    assert_eq "/run/secrets/env/dev-env:/run/secrets/env/mounted:/run/secrets/env/dev-project-grfn-secrets:/run/secrets/env/extra:/tmp/dev-startup-env" \
      "$(jq --raw-output '.[] | select(.name == "DEV_ENV_DIRS") | .value' <<<"$env")"
    # shellcheck disable=SC2016
    assert_eq '$(DEV_ENV_DIRS)' "$(jq --raw-output '.[] | select(.name == "DOTFILES_ENV_DIRS") | .value' <<<"$env")"
    assert_eq true "$(jq '(map(.name) | index("DEV_ENV_DIRS")) < (map(.name) | index("DOTFILES_ENV_DIRS"))' <<<"$env")"
  done
}

test_workload_project_ssh_secrets() {
  stub_pod_spec_inputs '{}'
  local variant secrets
  for variant in workspace helper; do
    secrets="$(project_pod_spec grfn "$variant" | jq --raw-output '.spec.volumes[] | select(.secret) | "\(.name)=\(.secret.secretName)"')"
    assert_contains "$secrets" "ssh-identity=dev-project-grfn-ssh-identity"
    assert_contains "$secrets" "ssh-authorized-keys=dev-project-grfn-ssh-authorized-keys"
  done
}

test_workload_explicit_definition() {
  stub_pod_spec_inputs '{"env": {"A": "stored"}, "secrets": ["stored-secret"]}'
  local deployment
  deployment="$(project_deployment grfn 1 '{"env": {"A": "edited"}, "secrets": ["edited-secret"]}')"
  assert_eq edited "$(jq --raw-output '.spec.template.spec.containers[0].env[] | select(.name == "A") | .value' <<<"$deployment")"
  assert_contains "$(jq --raw-output '.spec.template.spec.volumes[].secret.secretName // empty' <<<"$deployment")" edited-secret
  assert_not_contains "$deployment" stored
}

# Print the names of the containers, the volumes, the dev env vars and the dev volume mounts of a pod spec
pod_spec_parts() {
  jq --raw-output '
    "containers: \(.spec.containers | map(.name) | join(" "))",
    "volumes: \(.spec.volumes | map(.name) | join(" "))",
    "env: \(.spec.containers[0].env | map(.name) | join(" "))",
    "mounts: \(.spec.containers[0].volumeMounts | map(.name) | join(" "))"
  '
}

test_workload_engine_buildkit() {
  stub_pod_spec_inputs '{}' buildkit
  local spec parts
  spec="$(project_pod_spec grfn workspace)"
  parts="$(pod_spec_parts <<<"$spec")"
  assert_contains "$parts" "containers: dev buildkitd"$'\n'
  assert_contains "$parts" "buildkit-state"
  assert_contains "$parts" "DEV_BUILDKIT_ADDR BUILDX_BUILDER"
  assert_not_contains "$parts" docker
  assert_not_contains "$parts" DOCKER
  assert_not_contains "$parts" DEV_NODE_IP
  local config
  config="$(jq --raw-output '.spec.containers[] | select(.name == "buildkitd") | .env[] | select(.name == "BUILDKITD_CONFIG") | .value' <<<"$spec")"
  assert_eq "$(buildkitd_config)" "$config"
  assert_contains "$config" '[registry."push.example"]'
}

test_workload_engine_docker() {
  stub_pod_spec_inputs '{}' docker
  local spec parts
  spec="$(project_pod_spec grfn workspace)"
  parts="$(pod_spec_parts <<<"$spec")"
  assert_contains "$parts" "containers: dev dockerd"$'\n'
  assert_contains "$parts" "docker-socket"
  assert_contains "$parts" "docker-state"
  assert_contains "$parts" "DOCKER_HOST"
  assert_not_contains "$parts" buildkit
  assert_not_contains "$parts" BUILDX
  assert_not_contains "$parts" docker-proxy
  assert_not_contains "$parts" DEV_NODE_IP
  local dockerd
  dockerd="$(jq --compact-output '.spec.containers[] | select(.name == "dockerd")' <<<"$spec")"
  assert_eq "/Users/tk/projects/grfn" "$(jq --raw-output '.env[] | select(.name == "DEV_PROJECT_ROOT") | .value' <<<"$dockerd")"
  assert_eq push.example "$(jq --raw-output '.env[] | select(.name == "DEV_REGISTRY_PUSH") | .value' <<<"$dockerd")"
  assert_eq "/Users/tk/projects/grfn" "$(jq --raw-output '.volumeMounts[] | select(.name == "project") | .mountPath' <<<"$dockerd")"
}

test_workload_engine_host() {
  stub_pod_spec_inputs '{}' host
  local spec parts
  spec="$(project_pod_spec grfn workspace)"
  parts="$(pod_spec_parts <<<"$spec")"
  assert_contains "$parts" "containers: dev docker-proxy"$'\n'
  assert_contains "$parts" "docker-socket"
  assert_contains "$parts" "node-docker-socket"
  assert_contains "$parts" "DOCKER_HOST"
  assert_contains "$parts" "DEV_NODE_IP"
  assert_contains "$parts" "DEV_POD_UID"
  assert_not_contains "$parts" buildkit
  assert_not_contains "$parts" BUILDX
  assert_not_contains "$parts" dockerd
  assert_not_contains "$parts" docker-state
  local proxy
  proxy="$(jq --compact-output '.spec.containers[] | select(.name == "docker-proxy")' <<<"$spec")"
  assert_eq "/Users/tk/projects/grfn" "$(jq --raw-output '.env[] | select(.name == "DEV_PROJECT_ROOT") | .value' <<<"$proxy")"
  assert_eq true "$(jq --raw-output '.volumeMounts[] | select(.name == "project") | .readOnly' <<<"$proxy")"
  assert_eq /var/run/docker.sock "$(jq --raw-output '.spec.volumes[] | select(.name == "node-docker-socket") | .hostPath.path' <<<"$spec")"
}

test_workload_ca_certificates() {
  stub_pod_spec_inputs '{}'
  local variant spec
  for variant in workspace helper; do
    spec="$(project_pod_spec grfn "$variant")"
    assert_eq '{"name":"dev-ca-certificates","optional":true}' \
      "$(jq --compact-output '.spec.volumes[] | select(.name == "ca-certificates") | .configMap' <<<"$spec")"
    assert_eq '{"name":"ca-certificates","mountPath":"/run/dev-ca-certificates","readOnly":true}' \
      "$(jq --compact-output '.spec.containers[0].volumeMounts[] | select(.name == "ca-certificates")' <<<"$spec")"
    assert_eq /run/dev-ca-certificates \
      "$(jq --raw-output '.spec.containers[0].env[] | select(.name == "DEV_CA_CERTS_DIR") | .value' <<<"$spec")"
  done
}

test_workload_cluster_access() {
  local access spec context
  for access in none namespace cluster; do
    stub_pod_spec_inputs '{}'
    stub_access="$access"
    spec="$(project_pod_spec grfn workspace)"
    assert_eq dev-project "$(jq --raw-output '.spec.serviceAccountName' <<<"$spec")"
    context="$(jq --raw-output '.spec.containers[0].env[] | select(.name == "DEV_KUBE_CONTEXT") | .value' <<<"$spec")"
    if [[ "$access" == none ]]; then
      assert_eq "" "$context"
    else
      assert_eq ctx "$context"
    fi
    spec="$(project_pod_spec grfn helper)"
    assert_eq null "$(jq '.spec.serviceAccountName' <<<"$spec")"
    assert_not_contains "$spec" DEV_KUBE_CONTEXT
  done
}

test_workload_unknown_cluster_access() {
  stub_pod_spec_inputs '{}'
  stub_access=""
  assert_status 1 project_pod_spec grfn workspace
}

test_workload_container_engine_env() {
  local engine
  for engine in buildkit docker host; do
    stub_pod_spec_inputs '{}' "$engine"
    assert_eq "$engine" "$(project_pod_spec grfn workspace | jq --raw-output '.spec.containers[0].env[] | select(.name == "DEV_CONTAINER_ENGINE") | .value')"
  done
}

test_workload_helper_has_no_engine() {
  local engine parts
  for engine in buildkit docker host; do
    stub_pod_spec_inputs '{}' "$engine"
    parts="$(project_pod_spec grfn helper | pod_spec_parts)"
    assert_contains "$parts" "containers: dev"$'\n'
    assert_not_contains "$parts" buildkit
    assert_not_contains "$parts" BUILDX
    assert_not_contains "$parts" docker
    assert_not_contains "$parts" DOCKER
    assert_not_contains "$parts" DEV_NODE_IP
    assert_not_contains "$parts" DEV_POD_UID
    assert_not_contains "$parts" DEV_CONTAINER_ENGINE
    assert_not_contains "$parts" cache
  done
}

test_workload_dev_image_per_engine() {
  local engine spec env
  for engine in buildkit docker host; do
    stub_pod_spec_inputs '{}' "$engine"
    spec="$(project_pod_spec grfn workspace)"
    env="$(jq --raw-output '.spec.containers[0].env[].name' <<<"$spec")"
    if [[ "$engine" == host ]]; then
      assert_eq "dev-ns:t1 Never" "$(jq --raw-output '.spec.containers[0] | "\(.image) \(.imagePullPolicy)"' <<<"$spec")"
      assert_eq "dev-ns:t1 Never" "$(jq --raw-output '.spec.initContainers[0] | "\(.image) \(.imagePullPolicy)"' <<<"$spec")"
      assert_not_contains "$env" DEV_REGISTRY
    else
      assert_eq "pull.example/dev:t1 IfNotPresent" "$(jq --raw-output '.spec.containers[0] | "\(.image) \(.imagePullPolicy)"' <<<"$spec")"
      assert_contains "$env" DEV_REGISTRY_PUSH
      assert_contains "$env" DEV_REGISTRY_PULL
    fi
  done
}

# shellcheck disable=SC2329
test_workload_wait_unless_image_missing() {
  stub_pod_spec_inputs '{}' host
  stub_reasons=ErrImageNeverPull
  pod_waiting_reasons() { echo "$stub_reasons"; }
  slow_wait() { sleep 30; }
  local output status=0 start
  start="$SECONDS"
  output="$(wait_unless_image_missing "a=b" slow_wait 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_contains "$output" "does not have the image dev-ns:t1"
  [[ $((SECONDS - start)) -lt 10 ]] || fail "the wait continued after the image was found missing"
  stub_reasons=ContainerCreating
  assert_status 0 wait_unless_image_missing pod-1 true
  assert_status 3 wait_unless_image_missing pod-1 sh -c 'exit 3'
}

test_workload_unknown_engine() {
  stub_pod_spec_inputs '{}' podman
  assert_status 1 project_pod_spec grfn workspace
}

# shellcheck disable=SC2329
test_workload_deployment_change_restarts() {
  stub_pod_spec_inputs '{"env": {"A": "stored"}}'
  stub_running=true
  stub_replicas=1
  project_running() { [[ "$stub_running" == true ]]; }
  project_replicas() { echo "$stub_replicas"; }
  kube() {
    case "$1" in
      get) project_deployment grfn 1 ;;
      apply) cat ;;
    esac
  }
  assert_status 1 deployment_change_restarts grfn '{"env": {"A": "stored"}}' '[]'
  assert_status 0 deployment_change_restarts grfn '{"env": {"A": "edited"}}' '[]'
  assert_status 0 deployment_change_restarts grfn '{"env": {"A": "stored"}}' '["nvim"]'
  stub_replicas=0
  assert_status 1 deployment_change_restarts grfn '{"env": {"A": "edited"}}' '[]'
  stub_replicas=1
  stub_running=false
  assert_status 1 deployment_change_restarts grfn '{"env": {"A": "edited"}}' '[]'
}

test_workload_project_volume_layout() {
  stub_pod_spec_inputs '{}' docker '["nvim", "mise"]'
  local variant spec mounts
  for variant in workspace helper; do
    spec="$(project_pod_spec grfn "$variant")"
    mounts="$(jq --raw-output '.spec.containers[0].volumeMounts[] | select(.name == "project") | "\(.mountPath) \(.subPath)"' <<<"$spec")"
    assert_eq "/Users/tk/projects/grfn files"$'\n'"/Users/tk/.local/state/nvim state/nvim"$'\n'"/Users/tk/.local/state/mise state/mise" "$mounts"
    assert_eq "/mnt/dev-project null" "$(jq --raw-output '.spec.initContainers[0].volumeMounts[] | select(.name == "project") | "\(.mountPath) \(.subPath)"' <<<"$spec")"
    assert_contains "$(jq --raw-output '.spec.initContainers[0].command[]' <<<"$spec")" \
      "/mnt/dev-project/files"$'\n'"/mnt/dev-project/state/nvim"$'\n'"/mnt/dev-project/state/mise"
  done
  spec="$(project_pod_spec grfn workspace)"
  assert_eq "files" "$(jq --raw-output '.spec.containers[] | select(.name == "dockerd") | .volumeMounts[] | select(.name == "project") | .subPath' <<<"$spec")"
  assert_contains "$(jq --raw-output '.spec.initContainers[0].command[]' <<<"$spec")" "/Users/tk/.cache"$'\n'"/mnt/dev-state"$'\n'"/mnt/dev-state/zsh"
  stub_pod_spec_inputs '{}' host
  spec="$(project_pod_spec grfn workspace)"
  assert_eq "files true" "$(jq --raw-output '.spec.containers[] | select(.name == "docker-proxy") | .volumeMounts[] | select(.name == "project") | "\(.subPath) \(.readOnly)"' <<<"$spec")"
}

test_workload_helper_has_no_namespace_state() {
  stub_pod_spec_inputs '{}' buildkit '["nvim"]'
  local spec
  spec="$(project_pod_spec grfn helper)"
  assert_not_contains "$(jq --raw-output '.spec.volumes[].name' <<<"$spec")" state
  assert_not_contains "$(jq --raw-output '.spec.initContainers[0].command[]' <<<"$spec")" dev-state
}

test_workload_project_state_clash() {
  stub_pod_spec_inputs '{}' buildkit '["nvim", "zsh"]'
  local variant output
  for variant in workspace helper; do
    output="$(project_pod_spec grfn "$variant" 2>&1)" && fail "expected a refusal"
    assert_contains "$output" "state: zsh is a namespace state directory"
  done
  stub_pod_spec_inputs '{}' buildkit '["nvim"]'
  assert_status 0 project_pod_spec grfn workspace
}

test_workload_lifecycle_hooks() {
  stub_pod_spec_inputs '{"hooks": {"sync": "s", "startup": "docker compose up -d", "shutdown": "docker compose down"}}'
  local spec
  spec="$(project_pod_spec grfn workspace)"
  assert_eq "docker compose up -d" "$(jq --raw-output '.spec.containers[0].env[] | select(.name == "DEV_HOOK_STARTUP") | .value' <<<"$spec")"
  assert_eq "docker compose down" "$(jq --raw-output '.spec.containers[0].env[] | select(.name == "DEV_HOOK_SHUTDOWN") | .value' <<<"$spec")"
  assert_eq '["bash","-c","/opt/dotfiles/container/hook shutdown stop >/proc/1/fd/1 2>&1"]' \
    "$(jq --compact-output '.spec.containers[0].lifecycle.preStop.exec.command' <<<"$spec")"
  assert_eq 60 "$(jq '.spec.terminationGracePeriodSeconds' <<<"$spec")"

  spec="$(project_pod_spec grfn helper)"
  assert_not_contains "$(jq --raw-output '.spec.containers[0].env[].name' <<<"$spec")" DEV_HOOK_
  assert_eq null "$(jq '.spec.containers[0].lifecycle' <<<"$spec")"
  assert_eq 0 "$(jq '.spec.terminationGracePeriodSeconds' <<<"$spec")"
}

test_workload_without_lifecycle_hooks() {
  stub_pod_spec_inputs '{"hooks": {"sync": "s", "startup": ""}}'
  local spec
  spec="$(project_pod_spec grfn workspace)"
  assert_not_contains "$(jq --raw-output '.spec.containers[0].env[].name' <<<"$spec")" DEV_HOOK_
  assert_eq null "$(jq '.spec.containers[0].lifecycle' <<<"$spec")"
  assert_eq 60 "$(jq '.spec.terminationGracePeriodSeconds' <<<"$spec")"
}

# Stub the kube calls of with_shutdown_hook_output for a pod with or without a preStop hook
# Usage: stub_shutdown_kube <has-pre-stop>
# shellcheck disable=SC2034,SC2329
stub_shutdown_kube() {
  stub_pre_stop="$1"
  log_follower_pid=""
  cleanup_commands=()
  kube() {
    echo "kube $*" >>calls
    case "$1" in
      get)
        if [[ "$stub_pre_stop" == true ]]; then
          echo '{"items": [{"metadata": {"name": "p1"}, "spec": {"containers": [{"name": "dev", "lifecycle": {"preStop": {}}}]}}]}'
        else
          echo '{"items": [{"metadata": {"name": "p1"}, "spec": {"containers": [{"name": "dev"}]}}]}'
        fi
        ;;
      exec) echo 2025-01-01T00:00:00Z ;;
      logs) echo "[hook] Running the shutdown hook: x" ;;
    esac
  }
}

test_workload_shutdown_hook_output() {
  stub_shutdown_kube true
  local output
  output="$(NO_COLOR=1 with_shutdown_hook_output grfn echo stopped 2>&1)"
  assert_contains "$output" "[dev] Running the shutdown hook of grfn"
  assert_contains "$output" "    [hook] Running the shutdown hook: x"
  assert_contains "$output" "stopped"
  assert_contains "$(cat calls)" "kube logs --follow --since-time=2025-01-01T00:00:00Z p1 --container dev"
  assert_contains "$(cat calls)" "kube wait --for=delete pod/p1"
}

test_workload_shutdown_hook_output_without_hook() {
  stub_shutdown_kube false
  assert_eq stopped "$(with_shutdown_hook_output grfn echo stopped 2>&1)"
  assert_not_contains "$(cat calls)" "kube logs"
}
