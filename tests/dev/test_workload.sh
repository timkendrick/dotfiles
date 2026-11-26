# shellcheck shell=bash
# Tests of the generated pod specs

# Replace the cluster queries of project_pod_spec with fixed values
# Usage: stub_pod_spec_inputs <project-definition-json>
# shellcheck disable=SC2034,SC2329
stub_pod_spec_inputs() {
  stub_definition="$1"
  work_dir=""
  setting() {
    case "$1" in
      username) echo tk ;;
      node) echo node-1 ;;
      *) echo "" ;;
    esac
  }
  project_definition() { echo "$stub_definition"; }
  mounted_env_secrets() { :; }
  persisted_state_dirs() { echo zsh; }
  dev_image() { echo dev:test; }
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
  assert_status 1 deployment_change_restarts grfn '{"env": {"A": "stored"}}'
  assert_status 0 deployment_change_restarts grfn '{"env": {"A": "edited"}}'
  stub_replicas=0
  assert_status 1 deployment_change_restarts grfn '{"env": {"A": "edited"}}'
  stub_replicas=1
  stub_running=false
  assert_status 1 deployment_change_restarts grfn '{"env": {"A": "edited"}}'
}
