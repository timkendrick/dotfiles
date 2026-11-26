# syntax=docker/dockerfile:1

FROM ubuntu:26.04

ARG USERNAME
ARG USER_UID=1000
ARG USER_GID=1000
ARG USER_HOME=/home/$USERNAME

ENV DEBIAN_FRONTEND=noninteractive

# Install the base packages and mise
RUN --mount=type=bind,source=container/packages,target=/tmp/packages <<EOF
  set -eux
  apt-get update
  grep -v -e '^#' -e '^$' /tmp/packages | xargs apt-get install -y --no-install-recommends
  extrepo enable mise
  apt-get update
  apt-get install -y --no-install-recommends mise
  rm -rf /var/lib/apt/lists/*
  locale-gen en_US.UTF-8
EOF

ENV LANG=en_US.UTF-8

# Skip the system-wide compinit: the dotfiles run compinit themselves
RUN echo 'skip_global_compinit=1' >>/etc/zsh/zshenv

# Create the user, replacing the default ubuntu user that occupies UID 1000
RUN <<EOF
  set -eux
  test -n "$USERNAME"
  if id ubuntu >/dev/null 2>&1; then userdel --remove ubuntu; fi
  mkdir -p "$(dirname "$USER_HOME")"
  groupadd --gid "$USER_GID" "$USERNAME"
  useradd --create-home --home-dir "$USER_HOME" --uid "$USER_UID" --gid "$USER_GID" --shell /usr/bin/zsh "$USERNAME"
  echo "$USERNAME ALL=(ALL) NOPASSWD:ALL" >"/etc/sudoers.d/$USERNAME"
  chmod 440 "/etc/sudoers.d/$USERNAME"
  mkdir -p /opt/dotfiles /opt/mise /opt/rust /opt/dev-sshd
  chown "$USERNAME:$USERNAME" /opt/dotfiles /opt/mise /opt/rust /opt/dev-sshd
EOF

ENV USER_HOME=$USER_HOME

# Keep tool installs outside the home directory, so that a home volume does not hide them
ENV MISE_DATA_DIR=/opt/mise
ENV MISE_CONFIG_DIR=/opt/dotfiles/config/mise
ENV RUSTUP_HOME=/opt/rust/rustup
ENV CARGO_HOME=/opt/rust/cargo
# Host integration hooks (e.g. pbcopy / pbpaste) are installed at container/bin
ENV PATH=/opt/mise/shims:/opt/dotfiles/container/bin:/opt/dotfiles/bin:$PATH

USER $USERNAME
WORKDIR $USER_HOME

# Create the parents of the project and state volume mounts, so that they belong to the user
RUN mkdir -p "$USER_HOME/projects" "$USER_HOME/.local/state"

# Install the plugin packages, one plugin per step, so that a change to one plugin does not repeat the other installs
# Each step gets only the files that it uses, so that changes to other files do not repeat it.
COPY --chown=$USERNAME:$USERNAME scripts/install /opt/dotfiles/scripts/install
COPY --chown=$USERNAME:$USERNAME scripts/install.d/*.env.sh /opt/dotfiles/scripts/install.d/

COPY --chown=$USERNAME:$USERNAME config/apt /opt/dotfiles/config/apt
COPY --chown=$USERNAME:$USERNAME scripts/install.d/00-apt.linux.packages.sh /opt/dotfiles/scripts/install.d/
RUN /opt/dotfiles/scripts/install --packages --plugin apt \
  && sudo rm -rf /var/lib/apt/lists/*

# Install the mise tools, using temporary cache and data directories that the build then removes
COPY --chown=$USERNAME:$USERNAME config/mise /opt/dotfiles/config/mise
COPY --chown=$USERNAME:$USERNAME scripts/install.d/00-mise.packages.sh /opt/dotfiles/scripts/install.d/
COPY --chown=$USERNAME:$USERNAME bin/mise-utils /opt/dotfiles/bin/mise-utils
RUN XDG_CACHE_HOME=/tmp/build-cache XDG_DATA_HOME=/tmp/build-data \
    /opt/dotfiles/scripts/install --packages --plugin mise \
  && rm -rf /tmp/build-cache /tmp/build-data

# Install the nvim plugins, Mason packages and tree-sitter parsers in ~/.local/share/nvim, using temporary
# caches that the build then removes
COPY --chown=$USERNAME:$USERNAME config/nvim /opt/dotfiles/config/nvim
COPY --chown=$USERNAME:$USERNAME config/lazyvim /opt/dotfiles/config/lazyvim
COPY --chown=$USERNAME:$USERNAME scripts/install.d/nvim.packages.sh /opt/dotfiles/scripts/install.d/
RUN NO_COLOR=1 XDG_CACHE_HOME=/tmp/build-cache npm_config_cache=/tmp/build-cache/npm GOPATH=/tmp/build-go \
    DOTNET_CLI_HOME=/tmp/build-dotnet NUGET_PACKAGES=/tmp/build-cache/nuget/packages \
    NUGET_HTTP_CACHE_PATH=/tmp/build-cache/nuget/http NUGET_PLUGINS_CACHE_PATH=/tmp/build-cache/nuget/plugins \
    /opt/dotfiles/scripts/install --packages --plugin nvim \
  && if [ -d /tmp/build-go ]; then chmod -R u+w /tmp/build-go; fi \
  && rm -rf /tmp/build-cache /tmp/build-go /tmp/build-dotnet

COPY --chown=$USERNAME:$USERNAME . /opt/dotfiles

# Keep caches in ~/.cache, which the container platform can back with an ephemeral volume
ENV XDG_CACHE_HOME=$USER_HOME/.cache
ENV npm_config_cache=$USER_HOME/.cache/npm
ENV GOMODCACHE=$USER_HOME/.cache/go-mod
ENV BUN_INSTALL_CACHE_DIR=$USER_HOME/.cache/bun
ENV NX_CACHE_DIRECTORY=$USER_HOME/.cache/nx
ENV MBX_CACHE_DIR=$USER_HOME/.cache/mbx

LABEL devcontainer.metadata="[{\"remoteUser\":\"$USERNAME\",\"postStartCommand\":\"/opt/dotfiles/container/entrypoint --setup-only\"}]"

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/opt/dotfiles/container/entrypoint"]
