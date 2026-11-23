# Dev containers

The `dev` command runs the dotfiles in Linux containers in a Kubernetes cluster. Each project gets its own dev container. A dev container has:

- the same shell, editor and agent configuration as the Mac
- the same `mise` tool versions as the Mac
- a persistent project volume, and persistent shared state such as shell history
- an SSH server, for terminal and VS Code Remote-SSH sessions
- a BuildKit sidecar, for image builds inside the dev container

`dev` uses the current `kubectl` configuration. Use `--kubeconfig` and `--context` to select another cluster.

Each user gets a namespace named after the user (e.g. `tkendrick`). Use `--namespace` to select another namespace.

## Concepts

- **Project**: a named unit of work. It owns a volume, env vars, secrets, checkouts and a dev container.
- **Project root**: the directory that holds the project volume, `~/projects/<name>`.
- **Project container**: the dev container of one project.
- **Shared state**: personal files that all projects of a namespace share, e.g. shell history.
- **State volume**: the volume that holds the shared state.

## Quick start

Build the image in the cluster, create a project, and start its container:

```bash
dev build --node <node>
dev project create grfn --storage 50Gi
dev project start grfn
```

Pass `--node` on the first build only. It is required only when the cluster has more than one node. All the pods run on this node. Later commands read the node from the namespace settings.

`dev build` removes the BuildKit builder pod after the build. Use `--retain-builder` to keep it for debugging.

Open a shell in the project root:

```bash
dev project shell grfn
```

`dev project start` also adds an SSH host named `<project>.<namespace>.<context>.k8s` (e.g. `grfn.tkendrick.colima-k8s.k8s`):

```bash
ssh grfn.tkendrick.colima-k8s.k8s
```

The SSH connection goes through `kubectl`, so it needs no open ports. `dev project start` authorizes `~/.ssh/id_ed25519.pub` by default. Use `--ssh-public-key <path>` to select another key. On macOS, the SSH connection also forwards the clipboard: `pbcopy` and `pbpaste` in the dev container use the local clipboard (this requires `socat` locally).

## Home directory

The home directory of a project container is part of the container filesystem: the image contents plus a writable layer. Kubernetes discards the writable layer when it recreates the container. So the home directory resets to the image contents on each restart, and a restart loses every file outside the volumes below.

| Location | Volume |
| --- | --- |
| `~/projects/<name>` | Project volume |
| Persisted subdirectories of `~/.local/state` | State volume of the namespace |
| `~/.cache` | Ephemeral volume. The cluster deletes it with the pod |

Keep all work in the project root.

### Shared state

Each namespace has one state volume, `dev-state` (128Mi). Every project container of the namespace mounts it.

Persistence is opt-in, one tool directory at a time. The top-level directories of `config/dev/state/` in the dotfiles name the persisted subdirectories of `~/.local/state`. For each of them, the project container mounts the state volume subdirectory of the same name. Other subdirectories of `~/.local/state` reset on restart.

Example: with `config/dev/state/zsh/` and `config/dev/state/ssh/`, the project container has this layout:

```
~/.local/state/          container filesystem
~/.local/state/zsh/      state volume, subdirectory zsh
~/.local/state/ssh/      state volume, subdirectory ssh
~/.local/state/nvim/     container filesystem (lost on restart)
```

A change to `config/dev/state/` takes effect when a project container next starts or restarts.

The dotfiles keep these files in `~/.local/state`, on macOS and on Linux:

| File | Setting |
| --- | --- |
| zsh history | `HISTFILE=~/.local/state/zsh/history` |
| Node REPL history | `NODE_REPL_HISTORY=~/.local/state/node/repl_history` |
| SSH known hosts | `UserKnownHostsFile ~/.local/state/ssh/known_hosts` in `~/.ssh/config` |
| sshd host key | `~/.local/state/dev/sshd/` (dev containers only) |

All project containers of a namespace share one sshd host key, so the known hosts entry of one project container is valid for all of them.

The image must not ship files in a persisted subdirectory, because the mount hides them.

Several project containers can write the same state file at the same time. Tools that lock a file during a write (e.g. zsh history) handle this. Other tools can damage their files.

### State config

The state config in `config/dev/state/` mirrors the layout of `~/.local/state`. Each file in it is a rule: its path is a path pattern, and its content is the strategy that merges the matching state files (see "Merge strategies"). A rule file is usually a symlink to a strategy in `config/dev/merge-strategies/`. It can also be a custom executable.

```
config/dev/state/
  zsh/history            -> ../../merge-strategies/zsh-history
  node/repl_history      -> ../../merge-strategies/concat-dedupe-left
  ssh/known_hosts        -> ../../merge-strategies/concat-dedupe-left
  dev/**                 -> ../../merge-strategies/exclude
```

- The top-level directories are the persisted subdirectories. Their names must be literal.
- A persisted directory needs at least one rule file. Use a `**` rule with `exclude` to persist a directory without merging it.
- Each path component of a rule is a glob. `*` and `?` match within one component, `[...]` matches one character, and a `**` component matches any number of components.
- The rule with more path components wins. With equal components, a literal last component beats a glob, which beats `**`. If two such rules tie, the merge refuses.
- A state file whose name contains `*`, `?` or `[` cannot have a literal rule.

Worked example with the rules above, plus `nvim/*.log -> exclude`:

| File | Matching rules | Winner |
| --- | --- | --- |
| `zsh/history` | `zsh/history` | `zsh-history` |
| `dev/sshd/ssh_host_ed25519_key` | `dev/**` | `exclude` |
| `nvim/lsp.log` | `nvim/*.log` | `exclude` |
| `nvim/shada/main.shada` | None | Not merged. A warning if it differs |

## Merge strategies

A strategy merges two versions of one file. Strategies are executables in `config/dev/merge-strategies/`. They run on the local machine.

```
<strategy> <left-path|""> <right-path|"">
  exit 0  stdout is the merged file. dev writes it to both sides
  exit 1  conflict. The merge refuses
  exit 2  skip. dev leaves both sides unchanged
  exit 3  delete. dev deletes the file on both sides
```

An empty argument means that the file does not exist on that side.

| Strategy | Behavior |
| --- | --- |
| `left` | Take the left file. If the left file is missing, delete the file |
| `right` | Take the right file. If the right file is missing, delete the file |
| `left-else-right` | Take the left file. If the left file is missing, take the right file |
| `right-else-left` | Take the right file. If the right file is missing, take the left file |
| `exclude` | Skip |
| `concat-left` | Concatenate the lines, left lines first |
| `concat-right` | Concatenate the lines, right lines first |
| `concat-dedupe-left` | Concatenate the lines, left lines first, and drop later duplicate lines |
| `concat-dedupe-right` | Concatenate the lines, right lines first, and drop later duplicate lines |
| `zsh-history` | Merge the entries of two zsh history files, drop duplicate entries, and sort them by timestamp |

`zsh-history` exists because line-based merges break multi-line entries. A zsh history entry starts with `: <timestamp>:<duration>;`, and a line that ends with a backslash continues on the next line.

For `left` and `right`, the absence of a file wins. Use `left-else-right` to keep files that exist only on the right.

## Sync

A replica is one copy of a project or of the shared state on one cluster. Commands that sync replicas name them as sides: `<context>[/<namespace>]`, e.g. `colima-k8s` or `fortress-dev/tkendrick`. The namespace defaults to the namespace of the global options.

- A **handoff** is a one-way sync from a source replica to a target replica.
- A **merge** is a two-way sync. Both replicas end with the same merged content.
- A **diff** prints the plan of a merge and changes nothing.

All sync commands run on the local machine. Data moves through `kubectl exec` streams between the clusters.

### How a merge works

For each candidate file, dev compares the two replicas:

- Identical content on both sides: no action.
- The file exists on one side only, or the content differs: dev applies the matching rule.
- A differing file that matches no rule: dev skips it and prints it under "unmatched".

An `exclude` rule skips its files without a warning. dev recognizes `exclude` by name, and does not read these files.

There is no common base state. dev cannot tell "deleted on one side" from "never existed on the other side". The strategies decide how to treat a missing side.

dev reads the files that a strategy needs into a private temporary directory on the local machine (mode 700), and deletes it when the command exits. It writes the result to each side whose content differs from the result.

- File mode: the mode of the side whose content won, or the left mode for merged content.
- Symlinks: the link target is the content.
- Directories: rules match files. dev creates parent directories as needed.

In a handoff, every matched rule uses the `left` strategy, except `exclude` rules. The source is the left side. So the target ends as a copy of the source for the matched files, and the plan lists every deletion on the target.

The plan lists each differing file with its strategy and action, the unmatched files grouped by directory, the refusals, and the total size of the files to write. A merge refuses if a strategy reports a conflict, or if two state rules of equal rank match one file. A diff then exits with a non-zero status.

### State commands

```bash
dev state diff --left colima-k8s --right fortress-dev
dev state merge --left colima-k8s --right fortress-dev
dev state handoff --from colima-k8s --to fortress-dev [--dry-run]
dev state status [<project>]
```

The candidate files are the files in the persisted subdirectories of the state volume. The state config of the local dotfiles decides the persisted set and the rules.

State commands run in a helper pod that mounts the state volume. They do not require stopped project containers, because every project container of a namespace mounts the state volume. So a state merge can copy a file while a tool writes it.

`dev state status` lists the files of a running project container that a restart loses: files outside the volumes, and files in `~/.local/state` outside the persisted subdirectories. It lists only files that changed after the container setup. Use the list to find tools to persist. Without a project name, it uses the only running project container.

Example output:

```
Files that a restart of grfn loses (relative to /Users/tkendrick):
  .local/state/nvim/                                 12 files
  .config/gh/hosts.yml
```

## Projects

### Project resources

Each project uses these resources, labeled `dev.project=<name>`:

| Resource | Purpose |
| --- | --- |
| ConfigMap `dev-project-<name>` | Project config |
| PersistentVolumeClaim `dev-project-<name>` | Project root |
| Secret `dev-project-<name>-secrets` | Project secrets (see `dev env --project`) |
| Deployment `dev-project-<name>` | Project container |
| Service `dev-project-<name>-ssh` | Optional load balancer for the SSH server |

Project names have at most 30 characters: lowercase letters, digits and `-`. They start and end with a letter or digit.

### Project config

The project config has two keys:

- `project.yaml`: the env vars, secrets, hooks and checkouts of the project.
- `files`: the file rules for untracked files.

Example `project.yaml`:

```yaml
env:
  PI_CODING_AGENT_SESSION_DIR: ~/projects/grfn/.pi/agent/sessions
secrets: [grfn-secrets]
hooks:
  sync: ./scripts/setup
checkouts:
  - path: grfn
    vcs: jj
    url: git@gitlab.com:example/grfn.git
    hooks:
      sync: pnpm install
```

Fields:

- `env`: env vars of the project container. Values must be strings. A leading `~/` becomes the home directory of the container.
- `secrets`: other Secrets of the namespace. Each key becomes an env var in new shells, as for `dev-env`.
- `hooks.sync`: the project sync hook.
- `checkouts`: the VCS repositories of the project. `path` is relative to the project root. `vcs` is `jj` or `git`. `url` identifies the remote.

Validation is strict. `dev` rejects unknown fields, missing required fields and wrong types.

The project container also gets these env vars:

| Variable | Value |
| --- | --- |
| `DEV_PROJECT` | The project name |
| `DEV_PROJECT_ROOT` | The project root |
| `PNPM_CONFIG_STORE_DIR` | `<project root>/.pnpm-store`, so that pnpm can hard-link packages on the project volume |

### Project templates

`dev project create --template <file>` seeds the project config from a YAML file with the keys `project` (the `project.yaml` content) and `files` (the file rules). `dev` replaces `${PROJECT_NAME}` with the project name, and `${PROJECT_DIR}` with the project root. Without `--template`, the config has no env vars, checkouts or rules.

`config/dev/project-templates/default.yaml` is an example. It keeps the agent sessions on the project volume:

```yaml
project:
  env:
    PI_CODING_AGENT_SESSION_DIR: ${PROJECT_DIR}/.pi/agent/sessions
  checkouts: []
files: |
  .pi/agent/sessions/** left-else-right
  .pnpm-store/**        exclude
```

### Project commands

```bash
dev project create grfn --storage 50Gi [--template <file>]
dev project list                       # projects, container state and volume size
dev project show grfn                  # print both config keys
dev project edit grfn [--files]        # edit project.yaml, or the file rules
dev project start grfn
dev project stop grfn
dev project restart grfn
dev project shell grfn
dev project port-forward grfn 3000
dev project logs grfn [--container buildkitd] [--follow]
dev project delete grfn [--keep-volume]
```

- `create` requires `--storage`. The size sets the request of the project volume. Use `kubectl` to resize the volume later.
- `edit` validates the result. On an error, it reopens the editor with the errors at the top.
- `start` creates or updates the project Deployment, and waits for the container. It runs the image of the last `dev build`.
- `start --ssh-port <port>` exposes the SSH server through a load balancer. `--ssh-port 0` removes it.
- `stop` scales the Deployment to zero. The volume and the config remain.
- `restart` replaces the container. It applies the current image, state config and settings.
- A change to `project.yaml` restarts a running container. A stopped container uses the new config at the next `start`.
- `delete` deletes the project resources and the SSH host entry. It waits 10 seconds before it deletes the volume. Press Ctrl+C to abort, or use `--yes` to skip the wait. `--keep-volume` keeps the volume.

### Checkouts

A checkout is a VCS repository inside the project root. A checkout has one or more workspaces: jj workspaces or git worktrees. Workspaces can lie outside the checkout path, e.g. in a sibling directory, but they must lie inside the project root to sync.

```bash
dev project checkout add grfn grfn --vcs jj --url git@gitlab.com:example/grfn.git
dev project checkout adopt grfn tools          # record an existing repository
dev project checkout remove grfn tools [--keep-files]
dev project checkout list grfn
```

- `add` clones the repository and records it in `project.yaml`. It refuses a non-empty path unless `--overwrite` is given.
- `adopt` detects the VCS. A colocated jj repository matches both `jj` and `git`, so `adopt` then requires `--vcs`. `--url` must match a remote of the repository. It is optional if the repository has exactly one remote.
- `remove` deletes the config entry and the checkout directory. With `--keep-files`, the files stay and become untracked files of the project.

These commands run in the project container if it runs, and in a helper pod otherwise.

Checkout paths must not nest. Submodules are not supported.

### VCS adapters

Each checkout uses the VCS adapter that its `vcs` field names. An adapter is an executable in `config/dev/vcs-adapters/`. The project containers and helper pods run the adapters of the image. There are two adapters: `git`, and `jj` (colocated or not).

| Subcommand | Purpose |
| --- | --- |
| `detect <path>` | Exit 0 if the directory is a repository of this VCS |
| `remotes <path>` | Print the remote URLs |
| `check <path> <url>` | Print the findings that block or affect a sync |
| `workspaces <path>` | Print the workspace paths |
| `manifest <path> <url>` | Record the workspace state for a restore |
| `files <path>` | List the tracked files, and the untracked files that the VCS ignores |
| `clone <url> <path>` | Clone the repository |
| `restore <path> <url> <manifest-file>` | Fetch, recreate missing workspaces, and move each workspace to its recorded commit. Print the changed workspaces |

Run an adapter with `--help` for the exact formats. `check` prints one finding per line as `<kind> TAB <severity> TAB <detail>`:

| Kind | Severity | Adapters | Meaning |
| --- | --- | --- | --- |
| `unpushed` | `refuse` | jj, git | A commit is not pushed |
| `dirty` | `refuse` | jj, git | Uncommitted changes: a non-empty working-copy commit, or a dirty worktree |
| `conflicts` | `refuse` | jj, git | Conflicted commits or unmerged index entries |
| `divergent` | `refuse` | jj | One change ID on more than one visible commit |
| `stash` | `warn` | git | A stash stays on the source |

A commit is pushed if a ref of the configured remote reaches it. The configured remote is the remote whose URL equals the checkout `url` exactly. `check` fetches from that remote first.

- git: every local branch and every detached HEAD must be pushed. A local branch that no remote ref reaches counts as unpushed, even without an upstream.
- jj: every visible commit must be pushed, except the working-copy commits. Anonymous heads count as unpushed: bookmark and push them, or abandon them.

The manifests record:

- git: each worktree with its branch (or detached commit), and each local branch with its commit and upstream.
- jj: each workspace with the parents of its working-copy commit, and the bookmarks that track the remote.

A restore of a jj workspace starts a new empty working-copy commit on the recorded parents. A restore preserves commits, bookmarks, branches and jj change IDs. It loses the jj operation log and the evolution log.

Helper pods run git with `StrictHostKeyChecking=accept-new`, because nobody can confirm a host key prompt there.

### Sync hooks

A sync hook brings a workspace in line with its files after they change from outside the container, e.g. `pnpm install` after new commits arrive.

- A checkout sync hook (`checkouts[].hooks.sync`) runs in each changed workspace of the checkout.
- The project sync hook (`hooks.sync`) runs once in the project root, after the checkout sync hooks.

The hooks run with bash, with the env vars of the project container, including the mounted Secrets. The env var `DEV_HOOK_TRIGGER` names the operation that runs the hook: `add`, `handoff`, `merge`, `restore` or `manual`.

Run the hooks by hand:

```bash
dev project hook sync grfn               # all workspaces, then the project hook
dev project hook sync grfn grfn-feat     # only the listed workspaces (paths relative to the project root)
```

`checkout add` runs the checkout sync hook in the new workspace. It does not run the project sync hook.

## Ports

Forward local ports to ports of a project container. The forwarding runs until you press Ctrl-C:

```bash
dev project port-forward grfn 3000             # local port 3000 to port 3000
dev project port-forward grfn 8080:3000 5432   # local port 8080 to port 3000, and 5432 to 5432
```

The forwarded ports listen on `127.0.0.1`. Use `--address 0.0.0.0` to accept connections from other machines on your network. The forwarding stops when the container restarts.

SSH connections can also forward ports, for example `ssh -L 3000:localhost:3000 grfn.tkendrick.colima-k8s.k8s`. VS Code Remote-SSH forwards the ports of new servers automatically.

## Environment variables and secrets

`dev env` manages Kubernetes Secrets. Each key of a mounted Secret becomes an env var in new shells in the project containers.

Every project container mounts these Secrets:

- `dev-env`
- the Secrets that `dev env mount` added
- the project Secret `dev-project-<name>-secrets`
- the Secrets in the `secrets` field of the project config

```bash
dev env import zsh-env/.*.env              # copy local .env files into dev-env
dev env set GITLAB_TOKEN                   # prompt for the value (or read it from stdin)
dev env list                               # list the keys (not the values)
dev env mount aws-credentials              # mount another Secret in all project containers
dev env set API_KEY --project grfn         # set a key in the project Secret of grfn
```

Changes to Secret values reach new shells in about a minute, without a restart. `dev env mount` and `dev env unmount` restart the running project containers. They do not accept `--project`: add the Secret to the `secrets` field of the project config instead.

## SSH keys

The namespace has two SSH keys, one for each direction:

| Secret | Direction | Purpose |
| --- | --- | --- |
| `dev-ssh-authorized-keys` | Inbound | Public key that may log in to the project containers |
| `dev-ssh-identity` | Outbound | Private key that the containers use to connect to other hosts, mainly git remotes |

`dev project start` sets the inbound key. `dev ssh-key` manages the outbound key:

```bash
dev ssh-key generate      # create a new key and print its public key
dev ssh-key set <file>    # store an existing private key without a passphrase
dev ssh-key show          # print the public key
```

`generate` and `set` refuse to replace an existing key. Use `--force` to replace it. Add the public key to the git hosts, for example as a GitLab or GitHub SSH key.

The container entrypoint copies the key to `/tmp/dev-ssh-identity` and adds it as an `IdentityFile` for all hosts. Running containers use a new key after `dev project restart`. In an SSH session with agent forwarding, ssh tries the agent keys first.

## Install plugins

Git ignores the install plugins that start with a dot, so the image does not contain them. `dev plugins` copies such plugin files into the `dev-plugins` Secret. The project containers run the plugin files in this Secret together with the plugins in the image. See [install.md](./install.md#install-plugins) for the plugin file names.

```bash
dev plugins sync scripts/install.d/.*.sh   # replace the files in dev-plugins with the given files
dev plugins list                           # list the files
dev plugins reset                          # remove all files
```

`dev plugins sync` removes the files that are not in its arguments.

The project containers run the plugins when they start. Run `dev project restart <name>` to apply changes now. The containers run only `config` files and `env` files. They do not run `packages` files.

## Namespace commands

```bash
dev status          # settings, projects, state volume and registry tags
dev reset           # delete all projects, the state volume, and the env and plugin secrets
dev destroy         # also delete the registry, the settings, the SSH keys and the SSH host entries
```

`dev reset` keeps mounted Secrets that `dev` did not create, for example a Secret that another tool manages. It also keeps the registry, the settings and both SSH keys.

`dev reset` and `dev destroy` wait 10 seconds before they delete data. Press Ctrl+C to abort. Use `--yes` to skip the wait.

## Images

Each namespace has an image registry. The registry runs on the network of the node. The node pulls from it on `localhost`, without registry configuration.

- Push images to `$DEV_REGISTRY_PUSH` (e.g. `registry.tkendrick.svc:5000/app:1.0`).
- Refer to the same images in pod specs as `$DEV_REGISTRY_PULL` (e.g. `localhost:5000/app:1.0`).

For example, inside a project container:

```bash
docker buildx build --tag "$DEV_REGISTRY_PUSH/app:1.0" --push .
```

Pods that use these images must run on the same node as the registry.

The registry keeps its images in temporary storage. A registry restart loses the images. Run `dev build` again to restore them. Print the registry logs with `dev registry logs [--follow]`.

### Prune old dev images

Each `dev build` pushes a new tag of the dev image. The registry keeps the older tags until it restarts, and they use space on the node disk. A prune removes them:

```bash
dev registry prune --dry-run   # print the tags that a prune removes
dev registry prune
dev build --prune              # build, then prune
```

A prune keeps these tags of the dev image:

- the tag of the last build
- the tags that the project Deployments run, so that a restarted project container can pull its image

A prune does these steps:

1. Remove the other tags of the dev image from the registry.
2. Run the registry garbage collection. It deletes the manifests that have no tag, and then the layers that no manifest uses.

The garbage collection applies to all repositories in the registry. It deletes untagged manifests of your own images too.

Do not prune while an image push to the registry runs, for example a `docker buildx build --push` in a project container. The garbage collection can delete the layers of an image that is not complete, and the image is then damaged.

A prune does not remove images from the node. The kubelet deletes unused images from the node when the node disk is almost full.

The registry configuration has no layer metadata cache. The cache keeps deleted layers in memory, and a later push then skips the upload of those layers.

## Dev Containers

The image declares Dev Container metadata, so a project can use it as a base image:

```jsonc
// .devcontainer/devcontainer.json
{
  "image": "localhost:5000/dev:<tag>"
}
```

When a Dev Container starts, it registers the dotfiles configuration in the home directory. It does not start the SSH server.

## Limitations

- A project container loses tools that `mise use` adds when it restarts. Add the tools to `config/mise/mise.toml` and run `dev build` instead.
- A project container loses the caches in `~/.cache` when it restarts.
- The `sandbox` command has no effect on Linux. It runs the command without restrictions.
