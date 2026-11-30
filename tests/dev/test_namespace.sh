# shellcheck shell=bash
# Tests of the namespace setup

# Replace the cluster calls of cmd_namespace_setup with stubs
# Usage: stub_namespace_setup <settings-json>
# The save_settings stub writes the settings to saved-settings.json.
# shellcheck disable=SC2034,SC2329
stub_namespace_setup() {
  settings_json="$1"
  stub_clashes=""
  stub_running=""
  stub_outdated=""
  stub_runtime="docker://28.3.3"
  opt_engine=""
  opt_cluster_access=none
  opt_node=""
  opt_registry_port=""
  kubeconfig=""
  context=""
  namespace_from_option=false
  namespace=ns
  kube_args=()
  kubectl() {
    case "$*" in
      *containerRuntimeVersion*) echo "$stub_runtime" ;;
      *) echo node/only-node ;;
    esac
  }
  resolve_context() { echo ctx; }
  resource_exists() { [[ " $stub_clashes " == *" $1${2:+/$2} "* ]]; }
  is_dev_resource() { return 1; }
  ensure_namespace() { :; }
  ensure_registry() { echo ensure_registry >>calls.txt; }
  delete_registry() { echo delete_registry >>calls.txt; }
  remove_all_node_images() { echo remove_all_node_images >>calls.txt; }
  apply_cluster_access() { echo "apply_cluster_access $1" >>access-calls.txt; }
  save_settings() { echo "$settings_json" >saved-settings.json; }
  running_projects() { [[ -z "$stub_running" ]] || printf '%s\n' "$stub_running"; }
  project_access_outdated() { [[ " $stub_outdated " == *" $1 "* ]]; }
  whoami() { echo Tk; }
}

saved_setting() {
  jq --raw-output --arg key "$1" '.[$key] // empty' saved-settings.json
}

test_namespace_setup_first() {
  stub_namespace_setup '{}'
  opt_engine=docker
  cmd_namespace_setup 2>/dev/null
  assert_eq docker "$(saved_setting engine)"
  assert_eq only-node "$(saved_setting node)"
  assert_eq "$DEFAULT_REGISTRY_PORT" "$(saved_setting registry-port)"
  assert_eq tk "$(saved_setting username)"
  assert_eq none "$(saved_setting cluster-access)"
  assert_eq ctx "$(saved_setting context-name)"
}

test_namespace_setup_requires_cluster_access() {
  stub_namespace_setup '{}'
  opt_engine=docker
  opt_cluster_access=""
  assert_status 1 cmd_namespace_setup
  stub_namespace_setup '{"engine": "docker", "node": "n1", "registry-port": "5000", "username": "tk"}'
  opt_cluster_access=""
  local output status=0
  output="$(cmd_namespace_setup 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_contains "$output" "--cluster-access none|namespace|cluster"
  [[ ! -e saved-settings.json ]] || fail "the setup saved the settings"
  [[ ! -e access-calls.txt ]] || fail "the setup changed the cluster access"
}

test_namespace_setup_cluster_access_change() {
  stub_namespace_setup '{"engine": "docker", "node": "n1", "registry-port": "5000", "username": "tk"}'
  opt_cluster_access=cluster
  cmd_namespace_setup 2>/dev/null
  assert_eq cluster "$(saved_setting cluster-access)"
  settings_json="$(cat saved-settings.json)"
  opt_cluster_access=""
  cmd_namespace_setup 2>/dev/null
  assert_eq cluster "$(saved_setting cluster-access)"
  settings_json="$(cat saved-settings.json)"
  opt_cluster_access=namespace
  cmd_namespace_setup 2>/dev/null
  assert_eq namespace "$(saved_setting cluster-access)"
  assert_eq $'apply_cluster_access cluster\napply_cluster_access cluster\napply_cluster_access namespace' \
    "$(cat access-calls.txt)"
}

test_namespace_setup_access_restarts() {
  stub_namespace_setup '{"engine": "docker", "node": "n1", "registry-port": "5000", "username": "tk"}'
  stub_running=$'a\nb'
  stub_outdated=b
  opt_cluster_access=cluster
  local output
  output="$(cmd_namespace_setup 2>&1)"
  assert_not_contains "$output" "dev project restart --project a"
  assert_contains "$output" "dev project restart --project b"
}

# Replace kube with a stub that prints a Deployment whose pod spec is stub_spec
# shellcheck disable=SC2329
stub_deployment_spec() {
  stub_spec="$1"
  kube() { jq --null-input --argjson spec "$stub_spec" '{spec: {template: {spec: $spec}}}'; }
}

test_namespace_project_access_outdated() {
  stub_deployment_spec '{"containers": [{"name": "dev"}]}'
  assert_status 0 project_access_outdated a none
  stub_deployment_spec '{"serviceAccountName": "dev-project", "containers": [{"name": "dev", "env": []}]}'
  assert_status 1 project_access_outdated a none
  assert_status 0 project_access_outdated a cluster
  stub_deployment_spec '{"serviceAccountName": "dev-project", "containers": [{"name": "dev", "env": [{"name": "DEV_KUBE_CONTEXT", "value": "ctx"}]}]}'
  assert_status 0 project_access_outdated a none
  assert_status 1 project_access_outdated a namespace
  assert_status 1 project_access_outdated a cluster
}

test_namespace_setup_keeps_context_name() {
  stub_namespace_setup '{"engine": "docker", "cluster-access": "none", "context-name": "first"}'
  cmd_namespace_setup 2>/dev/null
  assert_eq first "$(saved_setting context-name)"
}

test_namespace_setup_requires_engine_first() {
  stub_namespace_setup '{}'
  assert_status 1 cmd_namespace_setup
  stub_namespace_setup '{"node": "n1", "registry-port": "5000", "username": "tk"}'
  assert_status 1 cmd_namespace_setup
}

test_namespace_setup_keeps_existing_placement() {
  stub_namespace_setup '{"node": "n1", "registry-port": "6000", "username": "me"}'
  opt_engine=buildkit
  cmd_namespace_setup 2>/dev/null
  assert_eq buildkit "$(saved_setting engine)"
  assert_eq n1 "$(saved_setting node)"
  assert_eq 6000 "$(saved_setting registry-port)"
  assert_eq me "$(saved_setting username)"
}

test_namespace_setup_fixed_node_and_port() {
  stub_namespace_setup '{"engine": "buildkit", "node": "n1", "registry-port": "5000", "username": "tk"}'
  opt_node=n2
  assert_status 1 cmd_namespace_setup
  opt_node=n1
  opt_registry_port=6000
  assert_status 1 cmd_namespace_setup
  opt_registry_port=5000
  assert_status 0 cmd_namespace_setup
}

test_namespace_setup_engine_change() {
  stub_namespace_setup '{"engine": "buildkit", "node": "n1", "registry-port": "5000", "username": "tk"}'
  stub_running=$'a\nb'
  opt_engine=docker
  local output
  output="$(cmd_namespace_setup 2>&1)"
  assert_eq docker "$(saved_setting engine)"
  assert_contains "$output" "dev project restart --project a"
  assert_contains "$output" "dev project restart --project b"
  settings_json="$(cat saved-settings.json)"
  output="$(cmd_namespace_setup 2>&1)"
  assert_not_contains "$output" "dev project restart"
}

test_namespace_setup_name_clashes() {
  stub_namespace_setup '{}'
  opt_engine=docker
  stub_clashes="deployment/registry"
  local output status=0
  output="$(cmd_namespace_setup 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_contains "$output" "deployment/registry"
  [[ ! -e saved-settings.json ]] || fail "the setup saved the settings"
  stub_clashes="clusterrolebinding/dev-ns-project"
  status=0
  output="$(cmd_namespace_setup 2>&1)" || status=$?
  assert_eq 1 "$status"
  assert_contains "$output" "clusterrolebinding/dev-ns-project"
}

test_namespace_setup_host_requires_docker_runtime() {
  stub_namespace_setup '{}'
  opt_engine=host
  stub_runtime="containerd://2.1.4"
  assert_status 1 cmd_namespace_setup
  [[ ! -e saved-settings.json ]] || fail "the setup saved the settings"
  stub_runtime="docker://28.3.3"
  cmd_namespace_setup 2>/dev/null
  assert_eq host "$(saved_setting engine)"
}

test_namespace_setup_image_store_changes() {
  stub_namespace_setup '{"engine": "buildkit", "node": "n1", "registry-port": "5000", "username": "tk", "image-tag": "t1"}'
  stub_clashes="deployment/registry"
  is_dev_resource() { return 0; }
  opt_engine=host
  local output
  output="$(cmd_namespace_setup 2>&1)"
  assert_eq "" "$(saved_setting image-tag)"
  assert_eq delete_registry "$(cat calls.txt)"
  assert_contains "$output" "dev image build"

  rm calls.txt
  settings_json="$(cat saved-settings.json)"
  set_setting image-tag t2
  opt_engine=docker
  cmd_namespace_setup 2>/dev/null
  assert_eq "" "$(saved_setting image-tag)"
  assert_eq $'remove_all_node_images\nensure_registry' "$(cat calls.txt)"
}

test_namespace_setup_same_image_store() {
  stub_namespace_setup '{"engine": "buildkit", "node": "n1", "registry-port": "5000", "username": "tk", "image-tag": "t1"}'
  opt_engine=docker
  local output
  output="$(cmd_namespace_setup 2>&1)"
  assert_eq t1 "$(saved_setting image-tag)"
  assert_eq ensure_registry "$(cat calls.txt)"
  assert_not_contains "$output" "dev image build"
}

test_namespace_require_setup() {
  stub_namespace_setup '{"node": "n1"}'
  assert_status 1 require_setup
  stub_namespace_setup '{"engine": "docker"}'
  local output
  output="$(require_setup 2>&1)" && fail "expected an error"
  assert_contains "$output" "has no cluster access setting"
  stub_namespace_setup '{"engine": "docker", "cluster-access": "none"}'
  assert_status 0 require_setup
}

# Replace kube with a stub that records each call, and the kind and name of each applied manifest
# shellcheck disable=SC2329
stub_access_kube() {
  namespace=ns
  kube() {
    if [[ "$*" == "apply --filename -" ]]; then
      local manifest
      manifest="$(cat)"
      jq --raw-output '"apply \(.kind)/\(.metadata.name)"' <<<"$manifest" >>kube-calls.txt
      echo "$manifest" >"manifest-$(jq --raw-output .kind <<<"$manifest").json"
    else
      echo "$*" >>kube-calls.txt
    fi
  }
}

test_namespace_apply_cluster_access_levels() {
  stub_access_kube
  apply_cluster_access none
  assert_eq $'apply ServiceAccount/dev-project\ndelete rolebinding dev-project --ignore-not-found\ndelete clusterrolebinding dev-ns-project --ignore-not-found' \
    "$(cat kube-calls.txt)"
  rm kube-calls.txt
  apply_cluster_access namespace
  assert_eq $'apply ServiceAccount/dev-project\napply RoleBinding/dev-project\ndelete clusterrolebinding dev-ns-project --ignore-not-found' \
    "$(cat kube-calls.txt)"
  assert_eq admin "$(jq --raw-output .roleRef.name manifest-RoleBinding.json)"
  rm kube-calls.txt
  apply_cluster_access cluster
  assert_eq $'apply ServiceAccount/dev-project\ndelete rolebinding dev-project --ignore-not-found\napply ClusterRoleBinding/dev-ns-project' \
    "$(cat kube-calls.txt)"
  assert_eq cluster-admin "$(jq --raw-output .roleRef.name manifest-ClusterRoleBinding.json)"
  assert_eq '[{"kind":"ServiceAccount","name":"dev-project","namespace":"ns"}]' \
    "$(jq --compact-output .subjects manifest-ClusterRoleBinding.json)"
  assert_eq dev "$(jq --raw-output '.metadata.labels["app.kubernetes.io/part-of"]' manifest-ClusterRoleBinding.json)"
}

test_namespace_delete_cluster_access() {
  stub_access_kube
  delete_cluster_access 2>/dev/null
  assert_eq $'delete serviceaccount/dev-project --ignore-not-found\ndelete rolebinding/dev-project --ignore-not-found\ndelete clusterrolebinding/dev-ns-project --ignore-not-found' \
    "$(cat kube-calls.txt)"
}

# Replace kubectl with a stub that prints stub_output, prints stub_error to stderr and exits with
# stub_status
# shellcheck disable=SC2034,SC2329
stub_settings_read() {
  work_dir=""
  namespace=ns
  kube_args=()
  context=ctx
  stub_output="$1"
  stub_error="$2"
  stub_status="$3"
  kubectl() {
    printf '%s' "$stub_output"
    printf '%s' "$stub_error" >&2
    return "$stub_status"
  }
}

test_namespace_load_settings() {
  stub_settings_read '{"data": {"engine": "host", "cluster-access": "none"}}' "Warning: something" 0
  load_settings
  assert_eq host "$(setting engine)"
  assert_eq "" "$settings_missing"
  assert_status 0 require_setup
}

test_namespace_load_settings_missing_configmap() {
  stub_settings_read "" 'Error from server (NotFound): configmaps "dev-settings" not found' 1
  load_settings
  assert_eq '{}' "$settings_json"
  assert_eq configmap "$settings_missing"
  local output
  output="$(require_setup 2>&1)" && fail "expected an error"
  assert_eq '[dev] Error: namespace ns of ctx is not set up: run "dev namespace setup"' "$output"
}

test_namespace_load_settings_missing_namespace() {
  stub_settings_read "" 'Error from server (NotFound): namespaces "ns" not found' 1
  load_settings
  assert_eq '{}' "$settings_json"
  assert_eq namespace "$settings_missing"
  local output
  output="$(require_setup 2>&1)" && fail "expected an error"
  assert_eq '[dev] Error: namespace ns does not exist on ctx: run "dev namespace setup"' "$output"
}

test_namespace_load_settings_other_error() {
  stub_settings_read "" $'The connection to the server 127.0.0.1:6443 was refused\nretry' 1
  local output
  output="$(load_settings 2>&1)" && fail "expected an error"
  assert_eq '[dev] Error: cannot read the settings of namespace ns of ctx:
  The connection to the server 127.0.0.1:6443 was refused
  retry' "$output"
}
