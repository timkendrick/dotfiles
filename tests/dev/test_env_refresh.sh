# shellcheck shell=bash
# Tests of the refresh of the running project containers after an env command changes a Secret
# refresh_env_secret sets the env_refresh_* variables.
# shellcheck disable=SC2154

# Replace kube with a stub that serves fixed deployments and pods, and records the annotate calls
# Usage: stub_env_refresh_cluster <deployments-json> <pods-json> [<annotate status>]
# shellcheck disable=SC2034,SC2329
stub_env_refresh_cluster() {
  stub_deployments="$1"
  stub_pods="$2"
  stub_annotate_status="${3:-0}"
  opt_secret=dev-env
  kube() {
    case "$1 $2" in
      "get deployments") printf '%s' "$stub_deployments" ;;
      "get pods") printf '%s' "$stub_pods" ;;
      "annotate pods")
        printf '%s\n' "$*" >>annotate-calls
        return "$stub_annotate_status"
        ;;
    esac
  }
}

# Print a deployment list in which each project mounts the given secret
# Usage: deployments_mounting <secret> <project>...
deployments_mounting() {
  local secret="$1"
  shift
  printf '%s\n' "$@" | jq --raw-input --slurp --arg secret "$secret" \
    '{items: (split("\n") | map(select(. != "")) | map({spec: {template: {spec: {volumes: [{secret: {secretName: $secret}}]}}}}))}'
}

# Print a pod list with one pod per <name>:<project>:<phase>:<secret> entry
pods_json() {
  printf '%s\n' "$@" | jq --raw-input --slurp '{items: (split("\n") | map(select(. != "") | split(":")) | map({
    metadata: {name: .[0], labels: {"dev.project": .[1]}},
    status: {phase: .[2]},
    spec: {volumes: [{secret: {secretName: .[3]}}]}
  }))}'
}

test_env_refresh_annotates_the_running_pods_that_mount_the_secret() {
  stub_env_refresh_cluster "$(deployments_mounting dev-env grfn sites)" "$(pods_json \
    grfn-1:grfn:Running:dev-env grfn-helper:grfn:Running:dev-env sites-1:sites:Running:dev-env \
    other-1:other:Running:other-secret old-1:sites:Succeeded:dev-env)"
  refresh_env_secret
  assert_eq " (refreshed: grfn, sites)" "$env_refresh_note"
  assert_eq true "$env_refreshed"
  local calls
  calls="$(<annotate-calls)"
  assert_contains "$calls" "annotate pods grfn-1 grfn-helper sites-1 --overwrite $ENV_UPDATED_ANNOTATION="
  assert_eq "Running shell processes retain their existing values" "$(log_env_refresh_result 2>&1 | sed 's/^\[dev\] //')"
}

test_env_refresh_without_running_pods() {
  stub_env_refresh_cluster "$(deployments_mounting dev-env grfn)" '{"items": []}'
  refresh_env_secret
  assert_eq "" "$env_refresh_note"
  assert_eq "" "$(log_env_refresh_result 2>&1)"
  [[ ! -e annotate-calls ]] || fail "annotated pods without running pods"
}

test_env_refresh_not_mounted() {
  stub_env_refresh_cluster "$(deployments_mounting dev-env grfn)" "$(pods_json grfn-1:grfn:Running:dev-env)"
  opt_secret=other-secret
  refresh_env_secret
  assert_eq " (not mounted)" "$env_refresh_note"
  [[ ! -e annotate-calls ]] || fail "annotated pods for a secret that no project mounts"
}

test_env_refresh_failure_warns() {
  stub_env_refresh_cluster "$(deployments_mounting dev-env grfn)" "$(pods_json grfn-1:grfn:Running:dev-env)" 1
  refresh_env_secret
  assert_eq "" "$env_refresh_note"
  assert_contains "$(log_env_refresh_result 2>&1)" \
    "Warning: could not refresh the project containers: new shells get the change within about a minute"
}

# shellcheck disable=SC2034,SC2329
test_env_set_logs_the_refreshed_projects() {
  stub_env_refresh_cluster "$(deployments_mounting dev-env grfn)" "$(pods_json grfn-1:grfn:Running:dev-env)"
  opt_project=""
  secret_data() { echo '{}'; }
  write_secret_data() { :; }
  assert_eq "[dev] Set TOKEN in dev-env (refreshed: grfn)
[dev] Running shell processes retain their existing values" "$(printf 'x' | cmd_env_set TOKEN 2>&1)"
}
