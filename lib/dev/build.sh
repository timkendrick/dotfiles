# shellcheck shell=bash
# Image build

# Print the image tag for the current commit
# If the working copy has changes, the tag ends in -dirty-<hash>, where the hash identifies the content
# of the working copy (including files that git does not track yet, except ignored files).
image_tag() {
  local tag
  tag="$(git -C "$DOTFILES_PATH" rev-parse --short HEAD)"
  if [[ -z "$(git -C "$DOTFILES_PATH" status --porcelain --untracked-files=normal --ignore-submodules=none)" ]]; then
    echo "$tag"
    return
  fi
  local index_path tree
  index_path="$(mktemp)"
  cp "$(git -C "$DOTFILES_PATH" rev-parse --git-path index)" "$index_path"
  tree="$(
    cd "$DOTFILES_PATH"
    GIT_INDEX_FILE="$index_path" git add --all
    GIT_INDEX_FILE="$index_path" git write-tree
  )"
  rm -f "$index_path"
  echo "$tag-dirty-${tree:0:7}"
}

# Copy the files of the working copy (including submodules) into a directory
# Files that git ignores, such as the secret zsh-env files, are not copied.
write_build_context() {
  local dir="$1"
  (
    cd "$DOTFILES_PATH"
    { git ls-files -z --recurse-submodules; git ls-files -z --others --exclude-standard; } \
      | while IFS= read -r -d '' path; do
        if [[ -e "$path" || -L "$path" ]]; then
          printf '%s\0' "$path"
        fi
      done \
      | tar --null --files-from - --create --file - \
      | tar --extract --file - --directory "$dir"
  )
}

cmd_build() {
  if uses_node_image_store && [[ "$opt_retain_builder" == true ]]; then
    die "engine host builds in the Docker daemon of the node, without a builder pod: --retain-builder does not apply"
  fi
  local tag
  tag="$(image_tag)"
  ensure_work_dir
  mkdir -p "$work_dir/context"
  write_build_context "$work_dir/context"
  local build_args=(
    --file "$work_dir/context/$DOCKERFILE_PATH"
    --build-arg "USERNAME=$(setting username)"
    --build-arg "USER_HOME=$(user_home)"
  )
  if uses_node_image_store; then
    build_in_node_docker "$tag" "${build_args[@]}"
  else
    build_with_builder_pod "$tag" "${build_args[@]}"
  fi

  set_setting image-tag "$tag"
  save_settings
  log "Built $(dev_image)"
  if [[ "$opt_prune" == true ]]; then
    prune_dev_images || log "Warning: the image prune failed. Run \"dev image prune\" to try again."
  fi
  log "Run \"dev project start --project <name>\" to start a project container with this image"
}

# Build the dev image in the node's Docker daemon, which keeps its build cache between builds
# Usage: build_in_node_docker <tag> <build-argument>...
build_in_node_docker() {
  local tag="$1"
  shift
  local image
  image="$(node_image_repository):$tag"
  open_node_docker
  log "Building $image in the Docker daemon of node $(setting node)"
  node_docker buildx build --builder default "$@" --tag "$image" "$work_dir/context" \
    || die "the image build failed"
}

# Build the dev image in a BuildKit pod on the node, and push it to the registry
# Usage: build_with_builder_pod <tag> <build-argument>...
build_with_builder_pod() {
  local tag="$1"
  shift
  local node arch image builder
  node="$(setting node)"
  arch="$(kubectl ${kube_args[@]+"${kube_args[@]}"} get node "$node" --output "jsonpath={.metadata.labels.kubernetes\.io/arch}")"
  [[ -n "$arch" ]] || die "cannot read the architecture of node $node"
  image="$(registry_push_host)/dev:$tag"
  builder="dev-builder-$(dns_label "$(resolve_context)")-$namespace"

  buildkitd_config >"$work_dir/buildkitd.toml"
  write_minified_kubeconfig "$work_dir/kubeconfig"

  if ! KUBECONFIG="$work_dir/kubeconfig" docker buildx inspect "$builder" >/dev/null 2>&1; then
    log "Creating BuildKit builder $builder on node $node"
    KUBECONFIG="$work_dir/kubeconfig" docker buildx create \
      --name "$builder" \
      --driver kubernetes \
      --driver-opt "namespace=$namespace" \
      --driver-opt "nodeselector=$NODE_HOSTNAME_LABEL=$node" \
      --driver-opt timeout=10m \
      --buildkitd-config "$work_dir/buildkitd.toml" \
      --bootstrap >&2
  fi

  # Reuse the layers of the previous build, whose cache metadata the image itself contains
  local cache_args=(--cache-to type=inline)
  local previous_tag
  previous_tag="$(setting image-tag)"
  if [[ -n "$previous_tag" ]]; then
    cache_args+=(--cache-from "type=registry,ref=$(registry_push_host)/dev:$previous_tag")
  fi

  log "Building $image for linux/$arch"
  local build_status=0
  KUBECONFIG="$work_dir/kubeconfig" docker buildx build \
    --builder "$builder" \
    "${cache_args[@]}" \
    --platform "linux/$arch" \
    "$@" \
    --tag "$image" \
    --push \
    "$work_dir/context" || build_status=$?

  if [[ "$opt_retain_builder" == false ]]; then
    log "Removing BuildKit builder $builder"
    KUBECONFIG="$work_dir/kubeconfig" docker buildx rm "$builder" >&2 || true
  fi
  [[ "$build_status" -eq 0 ]] || die "the image build failed"
}


