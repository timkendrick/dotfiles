# shellcheck shell=bash
# Tests of the access to the node's Docker daemon

# shellcheck disable=SC2034,SC2329
stub_node_docker() {
  namespace=ns
  opt_dry_run=false
  setting() {
    case "$1" in
      engine) echo host ;;
      node) echo node-1 ;;
      image-tag) echo t3 ;;
      *) echo "" ;;
    esac
  }
  open_node_docker() { :; }
  kept_image_tags() { printf '%s\n' t3 t1; }
  node_image_tags() { printf '%s\n' t1 t2 t3 t4; }
  remove_node_images() { echo "removed: $*" >removed.txt; }
}

test_node_docker_relay_pod_spec() {
  stub_node_docker
  local spec proxy_image
  spec="$(docker_relay_pod_spec)"
  proxy_image="$(yq '.spec.template.spec.containers[] | select(.name == "docker-proxy") | .image' \
    "$K8S_BASE_PATH/project/deployment.yaml")"
  assert_eq "$proxy_image" "$(jq --raw-output '.containers[0].image' <<<"$spec")"
  assert_eq node-1 "$(jq --raw-output '.nodeSelector["kubernetes.io/hostname"]' <<<"$spec")"
  assert_eq "TCP-LISTEN:$DOCKER_RELAY_PORT,bind=127.0.0.1,fork,reuseaddr" "$(jq --raw-output '.containers[0].args[0]' <<<"$spec")"
  assert_eq /var/run/docker.sock "$(jq --raw-output '.volumes[0].hostPath.path' <<<"$spec")"
}

test_node_docker_dev_image() {
  stub_node_docker
  assert_eq dev-ns:t3 "$(dev_image)"
  assert_eq Never "$(dev_image_pull_policy)"
}

test_node_docker_prune() {
  stub_node_docker
  prune_node_images 2>/dev/null
  assert_eq "removed: t2 t4" "$(cat removed.txt)"
}

test_node_docker_prune_dry_run() {
  stub_node_docker
  opt_dry_run=true
  local output
  output="$(prune_node_images 2>&1)"
  [[ ! -e removed.txt ]] || fail "the dry run removed images"
  assert_contains "$output" "Would remove dev-ns:t2"
  assert_contains "$output" "Would remove dev-ns:t4"
  assert_not_contains "$output" "dev-ns:t3"
}

test_node_docker_unkept_tags() {
  assert_eq $'b\nd' "$(unkept_tags $'a\nc' $'a\nb\nc\nd')"
  assert_eq "" "$(unkept_tags $'a\nb' $'a\nb')"
}
