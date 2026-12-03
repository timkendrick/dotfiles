# Dev containers

The `dev` command runs the dotfiles in Linux containers in a Kubernetes cluster. Each project gets its own dev container. A dev container has:

- the same shell, editor and agent configuration as the Mac
- the same `mise` tool versions as the Mac
- the nvim plugins (at the `lazy-lock.json` versions), Mason packages and tree-sitter parsers, installed in the image
- a persistent project volume with the project files and the project state, and persistent shared state such as shell history
- an SSH server, for terminal and VS Code Remote-SSH sessions
- a container engine sidecar, for `docker` commands inside the dev container (see [Container engines](#container-engines))

`dev` uses the current `kubectl` configuration. Use `--kubeconfig` and `--context` to select another cluster.

Each user gets a namespace named after the user (e.g. `tkendrick`). Use `--namespace` to select another namespace.

## Concepts

- **Project**: a named unit of work. It owns a volume, env vars, secrets, checkouts and a dev container.
- **Project root**: the directory that holds the project files, `~/projects/<name>`.
- **Project state**: the subdirectories of `~/.local/state` that each project keeps on its own project volume, e.g. the nvim state.
- **Project container**: the dev container of one project.
- **Shared state**: personal files that all projects of a namespace share, e.g. shell history.
- **State volume**: the volume that holds the shared state.

## Quick start

Set up the namespace, build the image in the cluster, create a project, and start its container:

```bash
dev namespace setup --engine buildkit --cluster-access none --node <node>
dev image build
dev project create --project grfn --storage 50Gi
dev project start --project grfn
```

`dev namespace setup` stores the namespace settings and starts the registry, except with the `host` engine. The other commands refuse to run until the setup is done. `--cluster-access` sets the Kubernetes API access of the project containers. `--node` is required only when the cluster has more than one node. All the pods run on this node. See [Namespace setup](#namespace-setup).

`dev image build` builds the image in a BuildKit builder pod and pushes it to the registry. It removes the builder pod after the build. Use `--retain-builder` to keep it for debugging. With the `host` engine, the Docker daemon of the node builds the image, without a builder pod. See [The `host` engine](#the-host-engine).

Open a shell in the project root:

```bash
dev project shell --project grfn
```

`dev project start` also adds an SSH host named `<project>.<namespace>.<context>.k8s` (e.g. `grfn.tkendrick.colima-k8s.k8s`):

```bash
ssh grfn.tkendrick.colima-k8s.k8s
```

The SSH connection goes through `kubectl`, so it needs no open ports. `dev project create` authorizes your default public key (e.g. `~/.ssh/id_ed25519.pub`) for SSH logins. See [SSH keys](#ssh-keys). On macOS, the SSH connection also forwards the clipboard: `pbcopy` and `pbpaste` in the dev container use the local clipboard (this requires `socat` locally).

SSH logins and `dev project shell` start in the project root. A command that `ssh` runs, e.g. `ssh grfn.tkendrick.colima-k8s.k8s ls`, runs in the home directory. The `.zlogin` of the dotfiles changes to the project root when a login shell starts in the home directory.

## Home directory

The home directory of a project container is part of the container filesystem: the image contents plus a writable layer. Kubernetes discards the writable layer when it recreates the container. So the home directory resets to the image contents on each restart, and a restart loses every file outside the volumes below.

| Location | Volume |
| --- | --- |
| `~/projects/<name>` | Project volume, subdirectory `files` |
| Project state directories in `~/.local/state` | Project volume, subdirectory `state/<name>` |
| Persisted subdirectories of `~/.local/state` | State volume of the namespace |
| `~/.cache` | Ephemeral volume. The cluster deletes it with the pod |

Keep all work in the project root. `dev project status` lists the files of a running project container that a restart loses. See [Project commands for sync](#project-commands-for-sync).

### Shared state

Each namespace has one state volume, `dev-state` (128Mi). Every project container of the namespace mounts it.

Persistence is opt-in, one tool directory at a time. The top-level directories of `config/dev/state/` in the dotfiles name the persisted subdirectories of `~/.local/state`. For each of them, the project container mounts the state volume subdirectory of the same name. Other subdirectories of `~/.local/state` reset on restart.

Example: with `config/dev/state/zsh/` and `config/dev/state/ssh/`, and a project state entry for `nvim`, the project container has this layout:

```
~/.local/state/          container filesystem
~/.local/state/zsh/      state volume, subdirectory zsh
~/.local/state/ssh/      state volume, subdirectory ssh
~/.local/state/nvim/     project volume, subdirectory state/nvim
~/.local/state/mise/     container filesystem (lost on restart)
```

A change to `config/dev/state/` takes effect when a project container next starts or restarts.

The dotfiles keep these files in `~/.local/state`, on macOS and on Linux:

| File | Setting |
| --- | --- |
| zsh history | `HISTFILE=~/.local/state/zsh/history` |
| Node REPL history | `NODE_REPL_HISTORY=~/.local/state/node/repl_history` |
| SSH known hosts | `UserKnownHostsFile ~/.local/state/ssh/known_hosts` in `~/.ssh/config` |
| sshd host key | `~/.local/state/dev/sshd/` (dev containers only) |
| jj repo and workspace config | `~/.config/jj/repos` and `~/.config/jj/workspaces` link to `~/.local/state/jj/` (dev containers only) |
| herdr session layout | `~/.config/herdr/session.json`, `session-history.json`, `session-snapshots` and `session-backups` link to `~/.local/state/herdr/` (dev containers only) |

jj stores the repo and workspace config outside the repository, in directories keyed by a random ID. A project keeps this config across restarts only with a `jj` project state entry. The default project template has one.

herdr saves the layout of its session next to its config. A project keeps the layout across restarts only with a `herdr` project state entry. A shutdown hook that stops the herdr server saves the last layout (see [Lifecycle hooks](#lifecycle-hooks)).

All project containers of a namespace share one sshd host key, so the known hosts entry of one project container is valid for all of them. The key survives a restart only if the state config persists `dev`, e.g. with the rule `dev/** -> exclude`. Otherwise each new container generates a new key, and SSH clients report a changed host key. The commands that start a project container print a warning in this case.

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

### Project state

Project state keeps a subdirectory of `~/.local/state` on the project volume, so that each project has its own copy. Use it for tools whose state belongs to one project, or that damage their files when several containers write them. For example, nvim keeps command history, marks and swap files in `~/.local/state/nvim`.

The `state` key of the project config lists the project state directories:

```yaml
state:
  - name: nvim
    files:
      - pattern: /shada/**
        strategy: left-else-right
      - pattern: "*.log"
        strategy: exclude
  - name: mise
```

The project volume has two top-level directories:

```
<project volume>/
  files/          mounted at ~/projects/<name>
  state/nvim/     mounted at ~/.local/state/nvim
  state/mise/     mounted at ~/.local/state/mise
```

- `name` is the name of the directory in `~/.local/state`. It has letters, digits, `.`, `_` and `-`.
- `files` is an optional list of file rules. The sync commands use them to merge the project state of two replicas (see [Sync](#sync)).
- The rules have the syntax of the project file rules (see [File rules](#file-rules)), and their paths are relative to the state directory. So `/shada/**` matches `~/.local/state/nvim/shada/main.shada`.
- A state file that matches no rule is not synced. The sync commands list it under "Unmatched state files" if it differs.
- A name must not be a namespace state directory, because both mount at `~/.local/state/<name>`. `dev project start` and `dev project restart` refuse such a config.
- A change to the names restarts a running project container. A change to the rules applies at the next merge, handoff or backup.

A rule that matches a directory applies to every file below it, and later rules cannot override it. So a `**` rule also matches `shada/`, and a later `/shada/**` rule matches nothing. Name the directories to exclude instead, e.g. `/swap/**`.

## Projects

### Project resources

Each project uses these resources, labeled `dev.project=<name>`:

| Resource | Purpose |
| --- | --- |
| ConfigMap `dev-project-<name>` | Project config |
| PersistentVolumeClaim `dev-project-<name>` | Project root and project state |
| Secret `dev-project-<name>-secrets` | Project secrets (see `dev project env`) |
| Secret `dev-project-<name>-ssh-identity` | SSH key that the project containers use to connect to other hosts (see [SSH keys](#ssh-keys)) |
| Secret `dev-project-<name>-ssh-authorized-keys` | Public keys that may log in to the project containers (see [SSH keys](#ssh-keys)) |
| Deployment `dev-project-<name>` | Project container |
| Service `dev-project-<name>-ssh` | Optional load balancer for the SSH server |

Project names have at most 30 characters: lowercase letters, digits and `-`. They start and end with a letter or digit.

### Project config

The project config is one YAML document with these keys:

- `project`: the env vars, secrets, hooks and checkouts of the project.
- `files`: the file rules for untracked files (see [File rules](#file-rules)).
- `state` (optional): the project state directories and their file rules (see [Project state](#project-state)).

`dev project show` prints the document, and `dev project edit` opens it in the editor. A project template has the same shape. The ConfigMap of the project stores the document in its `project.yaml` key.

Example:

```yaml
project:
  env:
    PI_CODING_AGENT_SESSION_DIR: ${PROJECT_DIR}/.pi/agent/sessions
  secrets: [grfn-secrets]
  hooks:
    sync: ./scripts/setup
  checkouts:
    - path: grfn
      vcs: jj
      url: git@gitlab.com:example/grfn.git
      options:
        track: [main, "glob:task/*"]
      hooks:
        sync: pnpm install
files:
  # Keep the agent sessions of both sides
  - pattern: .pi/agent/sessions/**
    strategy: left-else-right
state:
  - name: nvim
    files:
      - pattern: /shada/**
        strategy: left-else-right
```

Fields of `project`:

- `env`: env vars of the project container. Values must be strings. A leading `~/` becomes the home directory of the container. `${PROJECT_DIR}` becomes the project root, and `${PROJECT_NAME}` becomes the project name. The config keeps these placeholders, so it does not contain the project name. In the example, the project container of `grfn` gets `PI_CODING_AGENT_SESSION_DIR=/Users/<user>/projects/grfn/.pi/agent/sessions`.
- `secrets`: other Secrets of the namespace. Each key becomes an env var in new shells, as for `dev-env`.
- `hooks.sync`: the project sync hook (see [Sync hooks](#sync-hooks)).
- `hooks.startup` and `hooks.shutdown`: the lifecycle hooks of the project container (see [Lifecycle hooks](#lifecycle-hooks)).
- `checkouts`: the VCS repositories of the project. `path` is relative to the project root. `vcs` is `jj` or `git`. `url` identifies the remote. `options` holds the options of the VCS adapter (see [Adapter options](#adapter-options)).

Validation is strict. `dev` rejects unknown fields, missing required fields and wrong types.

`dev` stores the document in the layout of `yq`. Comments remain. Blank lines and the indentation of the original text do not.

The project container also gets these env vars:

| Variable | Value |
| --- | --- |
| `DEV_PROJECT` | The project name |
| `DEV_PROJECT_ROOT` | The project root |

### Project templates

`dev project create --template <file>` seeds the project config from a template: a project config document. A missing `project` key becomes a project without env vars or checkouts. A missing `files` key becomes an empty rule list. A missing `state` key means no project state directories. `dev` copies the template as written, with its comments. Use `${PROJECT_DIR}` and `${PROJECT_NAME}` in `env` values, as in the project config. Without `--template`, the config has no env vars, checkouts or rules. Keep your templates in `config/dev/project-templates/`.

### Project commands

```bash
dev project create --project grfn --storage 50Gi [--template <file>] [--ssh-authorized-key <file>]
dev project list                       # projects, container state and volume size
dev project show --project grfn        # print the project config
dev project edit --project grfn [--yes]  # edit the project config
dev project start --project grfn
dev project stop --project grfn
dev project restart --project grfn
dev project shell --project grfn
dev project port-forward --project grfn 3000
dev project logs --project grfn [--container buildkitd|dockerd] [--follow]
dev project delete --project grfn [--keep-volume]
```

- `create` requires `--storage`. The size sets the request of the project volume. Use `kubectl` to resize the volume later.
- `create` generates the SSH identity of the project and prints its public key. It authorizes the public key of `--ssh-authorized-key`, or your default public key, for SSH logins. See [SSH keys](#ssh-keys).
- `create` does not clone the checkouts of the template. It prints a `checkout sync` command for each of them. Add the public key to the git hosts before you run them.
- `edit` validates the result. On an error, it reopens the editor with the errors at the top.
- `edit` regenerates the project Deployment only if the `project` key or the project state names changed. A change to the file rules or the state rules applies at the next merge, handoff or backup.
- If the change restarts the running project container, `edit` prints the difference and waits for Enter. Ctrl+C discards the change. `--yes` skips the wait. A change to `env`, `secrets`, `hooks.startup`, `hooks.shutdown` or the project state names restarts the container. A change to `hooks.sync` or `checkouts` does not.
- `start` creates or updates the project Deployment, and waits for the container. It runs the image of the last `dev image build`.
- `start --ssh-port <port>` exposes the SSH server through a load balancer. `--ssh-port 0` removes it.
- `stop` scales the Deployment to zero. The volume and the config remain.
- `restart` replaces the container. It applies the current image, state config and settings.
- `start`, `stop` and `restart` print the output of the shutdown hook of a container that they stop or replace. `start` and `restart` print a warning if the startup hook fails. See [Lifecycle hooks](#lifecycle-hooks).
- A change to the `project` key or the project state names restarts a running container. A stopped container uses the new config at the next `start`.
- `delete` deletes the project resources and the SSH host entry. It prints the public key of the SSH identity, so that you can remove it from remote git hosts. It waits 10 seconds before it deletes the volume. Press Ctrl+C to abort, or use `--yes` to skip the wait. `--keep-volume` keeps the volume.

### Checkouts

A checkout is a VCS repository inside the project root. A checkout has one or more worktrees: git worktrees or jj workspaces. Worktrees can lie outside the checkout path, e.g. in a sibling directory, but they must lie inside the project root to sync.

```bash
dev project checkout add --project grfn --path grfn --vcs jj --url git@gitlab.com:example/grfn.git [--options '{"track":["main"]}']
dev project checkout adopt --project grfn --path tools   # record an existing repository
dev project checkout sync --project grfn --path grfn [--force] [--allow <kind>] [--dry-run]
dev project checkout remove --project grfn --path tools [--keep-files]
dev project checkout list --project grfn
```

- `add` clones the repository and records it in the project config. It refuses a non-empty path unless `--overwrite` is given. `--options` sets the adapter options, as a JSON object.
- `adopt` detects the VCS. A colocated jj repository matches both `jj` and `git`, so `adopt` then requires `--vcs`. `--url` must match a remote of the repository. It is optional if the repository has exactly one remote. The adapter reads the options from the repository config.
- `sync` makes one checkout match its remote. See [Checkout sync](#checkout-sync).
- `remove` deletes the config entry and the checkout directory. With `--keep-files`, the files stay and become untracked files of the project.

These commands run in the project container if it runs, and in a helper pod otherwise.

Checkout paths must not nest. Submodules are not supported.

#### Checkout at the project root

A checkout with the path `.` makes the project root itself the repository:

```bash
dev project checkout add --project dotfiles --path . --vcs jj --url https://github.com/timkendrick/dotfiles.git
```

- A checkout at `.` must be the only checkout of the project.
- `add` works in a non-empty project root. It clones into a temporary directory in the root, and then moves the entries of the clone into the root. If the root already has a file or directory with the name of an entry, `add` refuses and changes nothing. `--overwrite` does not apply.
- Every file rule applies inside the root checkout, because there is no part of the project outside it. A worktree nested in the root checkout is a boundary of its own (see "File rules").
- Extra worktrees must lie inside the root, so they nest inside the root checkout.
- `remove` without `--keep-files` deletes, in each worktree of the checkout, the tracked files and the `.git` and `.jj` data, and then the directories that became empty. Untracked and ignored files stay. For jj, "tracked" means jj's view after a snapshot: jj tracks every file that the repository does not ignore, so `remove` also deletes new files that the repository does not ignore.

#### Checkout sync

`dev project checkout sync --project <project> --path <path>` puts the worktree at the checkout path on the target branch of the remote:

1. Clone the checkout if it is missing or empty.
2. Fetch from the configured remote, and apply the adapter options.
3. Check the move of the worktree, and refuse on findings (see below).
4. Move the worktree. git checks out the target branch at the commit of its remote-tracking branch. jj starts a new empty working-copy commit on the remote bookmark.
5. Run the sync hooks of the changed worktrees, with `DEV_HOOK_TRIGGER=sync`.

The target branch is the `branch` option of the checkout, or the default branch of the remote. Other worktrees of the checkout stay unchanged.

The sync refuses in these cases:

| Kind | Meaning | Override |
| --- | --- | --- |
| `non-fast-forward` | The worktree is on another branch, or the target is not a descendant of its commit, e.g. after a force-push | `--force` |
| `dirty` | The worktree has uncommitted changes, or jj has a non-empty working-copy commit | `--allow dirty` |
| `conflicts` | The worktree has conflicts | `--allow conflicts` |
| `unpushed` | git: the move makes commits unreachable that no remote ref reaches | `--allow unpushed` |

A jj move does not lose commits: a non-empty working-copy commit stays as a separate head. `--dry-run` prints the target and the findings, and changes nothing.

The sync uses the configured URL. If the repository has no remote with that URL, or is not a repository of the configured VCS, the sync refuses. After `dev project edit`, dev prints the checkouts that need a sync, and the commands for checkouts with a new URL or VCS.

### VCS adapters

Each checkout uses the VCS adapter that its `vcs` field names. An adapter is an executable in `config/dev/vcs-adapters/`. The project containers and helper pods run the adapters of the image. There are two adapters: `git`, and `jj` (colocated or not).

| Subcommand | Purpose |
| --- | --- |
| `detect <path>` | Exit 0 if the directory is a repository of this VCS |
| `remotes <path>` | Print the remote URLs |
| `check <path> <url>` | Print the findings that block or affect a sync |
| `worktrees <path>` | Print the worktree paths |
| `manifest <path> <url>` | Record the worktree state for a restore |
| `files <path>` | List the tracked files, and the untracked files that the VCS ignores |
| `clone <url> <path> <options>` | Clone the repository, and apply the options |
| `remote-manifest <path> <url> <options>` | Fetch, and print a manifest that puts the worktree at the checkout path on the target branch of the remote |
| `check-restore <path> <url> <manifest-file>` | Fetch, and print the findings of a restore of the manifest |
| `restore <path> <url> <manifest-file> <options>` | Fetch, apply the options, recreate missing worktrees, and move each worktree to its recorded commit. Print the changed worktrees |
| `options <path> <url>` | Print the options that the repository config implies |
| `check-options <path> <url> <options>` | Print the differences between the options and the repository config, in the format of `check` |
| `validate-options <options>` | Print the errors of an options object |

Run an adapter with `--help` for the exact formats. `check` prints one finding per line as `<kind> TAB <severity> TAB <detail>`:

| Kind | Severity | Adapters | Meaning |
| --- | --- | --- | --- |
| `unpushed` | `refuse` | jj, git | A commit is not pushed |
| `dirty` | `refuse` | jj, git | Uncommitted changes: a non-empty working-copy commit, or a dirty worktree |
| `conflicts` | `refuse` | jj, git | Conflicted commits or unmerged index entries |
| `stash` | `warn` | git | A stash stays on the source |

jj divergence is not a finding. Without `unpushed` and `dirty` findings, every visible commit is either pushed or an empty working-copy commit. A fetch on the target reproduces the divergence of pushed commits. The restore replaces the working-copy commits. So a handoff loses no divergent work of the source.

A commit is pushed if a ref of the configured remote reaches it. The configured remote is the remote whose URL equals the checkout `url` exactly. `check` fetches from that remote first.

- git: every local branch and every detached HEAD must be pushed. A local branch that no remote ref reaches counts as unpushed, even without an upstream.
- jj: every visible commit must be pushed, except the working-copy commits. Anonymous heads count as unpushed: bookmark and push them, or abandon them.

The manifests record:

- git: each worktree with its branch (or detached commit), and each local branch with its commit and upstream.
- jj: each workspace with the parents of its working-copy commit, and the bookmarks that track the remote.

`check-restore` prints findings in the format of `check`, but only for the worktrees and branches that the restore moves:

| Kind | Severity | Meaning |
| --- | --- | --- |
| `dirty` | `refuse` | A worktree that moves has uncommitted changes |
| `conflicts` | `refuse` | A worktree that moves has conflicts |
| `unpushed` | `refuse` | git: the move of a branch or a detached HEAD makes commits unreachable that no remote ref or other branch reaches |
| `non-fast-forward` | `warn` | A worktree moves to another branch, or to a commit that does not descend from its current commit |

A restore of a jj workspace starts a new empty working-copy commit on the recorded parents. A restore preserves commits, bookmarks, branches and jj change IDs. It loses the jj operation log and the evolution log.

`check-options` prints findings in the format of `check`:

| Kind | Severity | Adapters | Meaning |
| --- | --- | --- | --- |
| `options` | `warn` | jj | The repository config does not match the `track` option (see [Adapter options](#adapter-options)) |

The git adapter stores no options, so it prints no findings.

#### Adapter options

`checkouts[].options` is a mapping that dev passes to the adapter as JSON. Each adapter validates its own options when dev stores the project config.

| Option | Adapters | Meaning |
| --- | --- | --- |
| `branch` | jj, git | Target branch of `checkout sync`. Default: the default branch of the remote |
| `track` | jj | List of bookmark patterns, e.g. `main` or `glob:task/*` |

A `track` entry is a jj [string pattern](https://docs.jj-vcs.dev/latest/revsets/#string-patterns). A bare name is a glob. After a clone or the fetch of a restore, the jj adapter:

1. tracks the remote bookmarks that match an entry.
2. sets the repository config `remotes.<remote>.auto-track-bookmarks` to the entries, so that jj also tracks matching bookmarks that a later fetch creates. This replaces an earlier value.

Without `track` entries, a clone or restore unsets `remotes.<remote>.auto-track-bookmarks`. If jj rejects a pattern, the adapter prints a warning and leaves the config unchanged.

The repository config can stop matching the `track` option, for example when a container loses the jj repository config. Then a plain `jj git fetch` does not track the new matching bookmarks. `dev project status` and `dev project diff` report such a checkout with an `options` finding. Run `dev project checkout sync` for the checkout to apply the options again. `checkout adopt` reads the repository value of `remotes.<remote>.auto-track-bookmarks` into a single `track` entry.

Helper pods run git with `StrictHostKeyChecking=accept-new`, because nobody can confirm a host key prompt there.

### Sync hooks

A sync hook brings a worktree in line with its files after they change from outside the container, e.g. `pnpm install` after new commits arrive.

- A checkout sync hook (`checkouts[].hooks.sync`) runs in each changed worktree of the checkout.
- The project sync hook (`hooks.sync`) runs once in the project root, after the checkout sync hooks.

The hooks run with bash, with the env vars of the project container, including the mounted Secrets and `DEV_PROJECT_NODE_PATH`. The env var `DEV_HOOK_TRIGGER` names the operation that runs the hook: `add`, `sync`, `handoff`, `merge`, `restore` or `manual`.

Run the hooks by hand:

```bash
dev project hook sync --project grfn                         # all worktrees, then the project hook
dev project hook sync --project grfn --worktree grfn-feat    # only the listed worktrees (paths relative to the project root)
```

`checkout add` runs the checkout sync hook in the new worktree. It does not run the project sync hook.

### Lifecycle hooks

The lifecycle hooks start and stop the services of a project together with the project container. For example, a project can start its database with Docker Compose:

```yaml
project:
  hooks:
    startup: docker compose up -d
    shutdown: docker compose down
```

- The startup hook (`hooks.startup`) runs each time the project container starts. The start can come from `dev project start`, `dev project restart`, a config change, a crash or a node restart.
- The shutdown hook (`hooks.shutdown`) runs each time the cluster stops the project container. The stop can come from `dev project stop`, `dev project restart`, a config change, an eviction or a node drain.

Both hooks run once, in the project root, with bash. They get the env vars of the project container, including the mounted Secrets and `DEV_PROJECT_NODE_PATH`. `DEV_HOOK_TRIGGER` is `start` for the startup hook, `stop` for the shutdown hook, and `manual` for `dev project hook`.

The project container starts in these steps:

1. Trust the CA certificates of the namespace (see [CA certificates](#ca-certificates)).
2. Register the dotfiles configuration, the builder and the SSH identity.
3. With the `docker` and `host` engines, wait up to 60 seconds for the Docker daemon.
4. Run the startup hook, and wait until it exits.
5. Start the SSH server. The container is then ready, and `dev project start` returns.

So the startup hook must exit. Start long-running services in the background, e.g. with `docker compose up -d` or `nohup`. A hook that does not exit blocks the SSH server, and `dev project start` stops waiting after 10 minutes.

A failed startup hook does not stop the container. The SSH server starts, and `dev project start` and `dev project restart` print a warning. `dev project status` shows the result of the startup hook. The output of the startup hook is in the log of the container:

```bash
dev project logs --project grfn
```

The shutdown hook runs before the cluster sends the stop signal to the container. The hook and the stop of the SSH server must complete within 60 seconds. After that time, the cluster kills the container. `dev` commands that stop or replace the project container print the output of the shutdown hook. A failed shutdown hook does not stop the shutdown.

The shutdown hook does not run if the container crashes, if the kernel kills it for lack of memory, or if the node fails.

Run the hooks by hand in the running project container:

```bash
dev project hook startup --project grfn
dev project hook shutdown --project grfn
```

Helper pods do not run the lifecycle hooks.

## Copy files

Copy files with `scp`, `sftp` or `rsync` through the SSH host of the project container:

```bash
scp ./notes.md grfn.tkendrick.colima-k8s.k8s:projects/grfn/            # local to container
scp grfn.tkendrick.colima-k8s.k8s:projects/grfn/out.csv .              # container to local
rsync -a ./data/ grfn.tkendrick.colima-k8s.k8s:projects/grfn/data/     # copy only changed files
sftp grfn.tkendrick.colima-k8s.k8s                                     # interactive session
```

- Relative remote paths start in the home directory, not in the project root.
- Copy files into the project root. A restart loses files elsewhere in the home directory (see [Home directory](#home-directory)).
- The project container must run, because the copy uses its SSH server.
- `rsync` must exist on the local machine too. macOS provides it.

## Ports

Forward local ports to ports of a project container. The forwarding runs until you press Ctrl-C:

```bash
dev project port-forward --project grfn 3000             # local port 3000 to port 3000
dev project port-forward --project grfn 8080:3000 5432   # local port 8080 to port 3000, and 5432 to 5432
```

The forwarded ports listen on `127.0.0.1`. Use `--address 0.0.0.0` to accept connections from other machines on your network. The forwarding stops when the container restarts.

SSH connections can also forward ports, for example `ssh -L 3000:localhost:3000 grfn.tkendrick.colima-k8s.k8s`. VS Code Remote-SSH forwards the ports of new servers automatically.

## Environment variables and secrets

`dev namespace env` and `dev project env` manage Kubernetes Secrets. Each key of a mounted Secret becomes an env var in new shells in the project containers.

- `dev namespace env` manages `dev-env` by default, or another Secret of the namespace with `--secret <name>`. It also mounts and unmounts Secrets in all project containers.
- `dev project env` manages the project Secret `dev-project-<name>-secrets`.

Every project container mounts these Secrets:

- `dev-env`
- the Secrets that `dev namespace env mount` added
- the project Secret `dev-project-<name>-secrets`
- the Secrets in the `secrets` field of the project config

```bash
dev namespace env import zsh-env/.*.env                    # copy local .env files into dev-env
dev namespace env set --key GITLAB_TOKEN                   # prompt for the value (or read it from stdin)
dev namespace env list                                     # list the keys (not the values)
dev namespace env mount --existing-secret aws-credentials  # mount another Secret in all project containers
dev project env set --project grfn --key API_KEY           # set a key in the project Secret of grfn
```

Each Secret key holds the value of one env var, as written. The project containers do not expand `$HOME` or other variables in Secret values.

`dev namespace env import` and `dev project env import` read `.env` files in a subset of the [.env format of the dotfiles](../README.md#format-of-the-env-files). `$HOME` is the only expansion in this subset.

| Line | Value |
| --- | --- |
| `NAME=value` | The text after `=`. It cannot contain a backslash. |
| `NAME='value'` | The text between the quotes, as written |
| `NAME="value"` | The text between the quotes. `\$`, `\\`, `\"` and `` \` `` give the second character, and `\n` gives a newline. Other backslashes stay. |

- In unquoted and double-quoted values, `$HOME` and `${HOME}` become the home directory of the project containers (`/Users/<username>`, from the namespace settings). `import` stores the result, so the Secret holds the container path.
- `import` refuses any other `$`, e.g. `$USER` or `${HOME:-x}`. A literal `$` needs single quotes, or `\$` in double quotes.
- Blank lines and lines that start with `#` are ignored. `import` refuses a file with any other line, and names the file and the line.

For example, with the username `tk`:

| Line | Stored value |
| --- | --- |
| `CONFIG=$HOME/.config` | `/Users/tk/.config` |
| `CONFIG="${HOME}/.config"` | `/Users/tk/.config` |
| `TOKEN='a$b'` | `a$b` |
| `TOKEN="a\$b"` | `a$b` |
| `TOKEN=a$b` | refused |

`edit` shows each key as a `NAME="value"` line in the same format, with `$` escaped as `\$`. It reads the edited lines with the same rules. So values with newlines, quotes or `$` can be edited.

### How the containers load the Secrets

Each project container mounts each Secret as a directory with one file per key. The container lists the directories in `DEV_ENV_DIRS`, separated by `:`, in the mount order above. The startup directory comes last: the container writes values such as `DEV_PROJECT_NODE_PATH` there when it starts. A later directory overrides an earlier one, so the project Secret overrides `dev-env`.

- The startup hook, the shutdown hook and the sync hooks load the directories in `DEV_ENV_DIRS` before they run.
- Shells load the directories through their startup files. The container also sets `DOTFILES_ENV_DIRS` to the value of `DEV_ENV_DIRS`, so the dotfiles `.zshenv` loads them in every zsh (see [Environment files](../README.md#environment-files)).

Changes to Secret values reach new shells without a restart. After `set`, `unset`, `import` and `edit`, `dev` updates the `dev.env-updated` annotation of the running project pods that mount the Secret. The annotation makes Kubernetes refresh the mounted files within seconds, instead of within about a minute. The log line names the refreshed projects, e.g. `Set TOKEN in dev-env (refreshed: grfn, sites)`, or shows `(not mounted)` if no project mounts the Secret. Open shells and running processes keep their values until they restart.

`dev namespace env mount` and `dev namespace env unmount` restart the running project containers. To mount a Secret in the containers of one project only, add it to the `secrets` field of the project config instead.

## SSH keys

Each project has its own SSH keys, one for each direction:

| Secret | Direction | Purpose |
| --- | --- | --- |
| `dev-project-<name>-ssh-identity` | Outbound | Private key that the project containers use to connect to other hosts, mainly git remotes |
| `dev-project-<name>-ssh-authorized-keys` | Inbound | Public keys that may log in to the project containers |

Register the identity of a project only on the git hosts that the project needs. The containers of other projects cannot use it.

### SSH identity

`dev project create` generates the identity and prints its public key. Add the public key to the git hosts, for example as a GitLab or GitHub SSH key.

```bash
dev project ssh-identity rotate --project grfn          # replace the key with a new key
dev project ssh-identity set --project grfn <file>      # replace the key with an existing private key without a passphrase
dev project ssh-identity show --project grfn            # print the public key
```

`rotate` and `set` print the old and the new public key, so that you can update the git hosts. `dev` generates keys in a private temporary directory on the local machine, and deletes the directory after it stores the key.

The container entrypoint copies the key to `/tmp/dev-ssh-identity` and adds it as an `IdentityFile` for all hosts. Running containers use a new key after `dev project restart`. In an SSH session with agent forwarding, ssh tries the agent keys first.

`dev project start`, `restart` and the commands that start a helper pod refuse if the project has no identity. Run `dev project ssh-identity rotate` to create one.

### Authorized keys

`dev project create` authorizes one public key: the file of `--ssh-authorized-key`, or the first of `~/.ssh/id_{ed25519,ed25519_sk,ecdsa,ecdsa_sk,rsa}.pub`. If neither exists, `create` warns, and SSH logins fail until you add a key.

```bash
dev project ssh-authorized-key add --project grfn ~/.ssh/id_ed25519.pub
dev project ssh-authorized-key list --project grfn
dev project ssh-authorized-key remove --project grfn --fingerprint SHA256:x9fK...
```

- `add` takes a file with exactly one public key. If the key is already authorized, `add` prints a notice and changes nothing.
- `list` prints the fingerprint, the type and the comment of each key.
- `remove` takes a fingerprint as `list` prints it. If no key remains, `remove` warns that SSH logins fail.

Example:

```
$ dev project ssh-authorized-key list --project grfn
SHA256:x9fK...  ED25519  tk@laptop
SHA256:Qm3a...  ED25519  tk@desktop
```

Running containers use the changed keys after `dev project restart`.

## Install plugins

Git ignores the install plugins that start with a dot, so the image does not contain them. `dev namespace config plugins` copies such plugin files into the `dev-plugins` Secret. The project containers run the plugin files in this Secret together with the plugins in the image. See [install.md](./install.md#install-plugins) for the plugin file names.

```bash
dev namespace config plugins sync scripts/install.d/.*.sh   # replace the files in dev-plugins with the given files
dev namespace config plugins list                           # list the files
dev namespace config plugins reset                          # remove all files
```

`dev namespace config plugins sync` removes the files that are not in its arguments.

The project containers run the plugins when they start. Run `dev project restart --project <name>` to apply changes now. The containers run only `config` files and `env` files. They do not run `packages` files.

## CA certificates

The project containers can trust extra certificate authorities (CAs), for example the CA of a local cluster that signs the certificates of its services. Each namespace has a list of named CA certificate entries. Each project container and helper pod trusts the certificates of all entries when it starts.

An entry gets its certificates from one of these sources:

- a key of a Secret, which can be in another namespace, e.g. the CA of a cert-manager issuer
- a local file with one or more PEM certificates

```bash
dev namespace ca-certs add --name local-ca --from-secret cert-manager/cert-manager-root-secret
dev namespace ca-certs add --name corp corp-root.pem
dev namespace ca-certs list
dev namespace ca-certs remove --name corp
```

- `--name` names the entry. It has at most 63 lowercase letters, digits and `-`, and starts and ends with a letter or digit.
- `--from-secret` takes `<namespace>/<name>`. `--key` selects the key of the Secret, and defaults to `ca.crt`.
- `add` refuses a name that exists. Use `--overwrite` to replace the entry.
- `add` refuses text that is not one or more PEM certificates. It warns about certificates that are not CA certificates, or that expired, and adds them anyway.
- `add` and `remove` print the `dev project restart` commands of the running project containers. The containers trust the change after a restart.
- These commands need `openssl` on the local machine.

Example output of `list`, with one line for each certificate. The columns are separated by tabs:

```
local-ca  cert-manager/cert-manager-root-secret:ca.crt  CN=local-root-ca  2026-09-01
corp      file                                          CN=Corp Root CA  2031-01-15
```

### How the containers trust the certificates

`dev` stores the entries in the `dev-settings` ConfigMap, and the certificates in the `dev-ca-certificates` ConfigMap, as `<name>.crt`. Kubernetes lets a pod mount only the Secrets of its own namespace. So `dev` reads a Secret source with your kubeconfig, and copies only the selected key. A CA Secret often also holds the private key of the CA. That key stays in its namespace.

The CA of a Secret can change, e.g. when cert-manager renews it. So `dev` copies the certificates of each Secret entry again before it starts a project container or a helper pod. If the Secret or the key is missing, or does not hold a valid certificate, `dev` prints a warning and keeps the last copy. The project containers that run already get the new certificate at their next restart.

When a project container or a helper pod starts, it copies each certificate to its own file in `/usr/local/share/ca-certificates/dev/`, and runs `update-ca-certificates`. If this fails, the container logs a warning and starts anyway.

`update-ca-certificates` updates the trust store of the system, which `curl`, `git`, Go and OpenSSL use. Some tools use their own list of CAs instead, e.g. Node.js and the Python `certifi` package. Point them at the system list, e.g. with `NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt` in the `env` of the project config. The engine sidecars do not trust the certificates.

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
- A differing file that matches no rule: dev skips it and lists it under "Untracked files (no project sync rules)", "Unmatched state files (no project state rules)" for the project state, or "Unmatched files (no state rules)" for the shared state.

An `exclude` rule skips its files without a warning. dev recognizes `exclude` by name, and does not read these files.

A scan has two steps:

1. Each side lists the paths of its candidate files. dev matches the rules against these paths.
2. Each side hashes the files that no `exclude` rule matches. dev compares the hashes of the two sides.

So a large excluded directory, such as build output, costs a directory listing but no file reads. `dev project status` stops after step 1: it reads no file content.

There is no common base state. dev cannot tell "deleted on one side" from "never existed on the other side". The strategies decide how to treat a missing side.

dev reads the files that a strategy needs into a private temporary directory on the local machine (mode 700), and deletes it when the command exits. It writes the result to each side whose content differs from the result.

- File mode: the mode of the side whose content won, or the left mode for merged content.
- Symlinks: the link target is the content.
- Directories: rules match files. dev creates parent directories as needed.

In a handoff, every matched rule uses the `left` strategy, except `exclude` rules. The source is the left side. So the target ends as a copy of the source for the matched files, and the plan lists every deletion on the target.

The plan has the sections `Files` (each differing file with its strategy and action), the files that match no rule grouped by directory, `Refused` (only if there are refusals), and `Total` (the number and size of the files to write). The plan of a project also has a `State` section for the project state, with its own unmatched files and refusals, before `Total`. A refusal in either section stops the command before it writes anything. A merge refuses if a strategy reports a conflict, or if two state rules of equal rank match one file. A diff then exits with a non-zero status.

### State commands

```bash
dev namespace state diff --left colima-k8s --right fortress-dev
dev namespace state merge --left colima-k8s --right fortress-dev
dev namespace state handoff --from colima-k8s --to fortress-dev [--dry-run]
```

The candidate files are the files in the persisted subdirectories of the state volume. The state config of the local dotfiles decides the persisted set and the rules.

State commands run in a helper pod that mounts the state volume. They do not require stopped project containers, because every project container of a namespace mounts the state volume. So a state merge can copy a file while a tool writes it.

### Project sync principles

- History moves through the VCS remote only. No sync copies VCS internals (`.git`, `.jj`).
- A handoff source must be clean and pushed. The handoff checks this and refuses otherwise. It does not push.
- Untracked files sync only if a file rule matches them. Project state files sync only if a state rule matches them.
- A sync reports every differing file that it does not sync.
- Project handoff and project merge refuse if the project container of either side runs. Stop it with `dev project stop`.
- Every edge case refuses by default. `--allow <kind>` overrides one kind of refusal.

### File rules

The `files` key of the project config holds the file rules. Each rule maps a pattern to a strategy:

```yaml
files:
  - pattern: .pi/agent/sessions/**
    strategy: left-else-right
  - pattern: notes/**
    strategy: left-else-right
  - pattern: notes/todo.md
    strategy: concat-dedupe-left
  # Large build output
  - pattern: scratch/**
    strategy: exclude
  - pattern: grfn/.env
    strategy: left
  - pattern: project/*/.tt/workspace
    strategy: exclude
```

- Each rule has exactly the fields `pattern` and `strategy`.
- Patterns use gitignore syntax. Paths are relative to the project root. Patterns cannot contain whitespace.
- A pattern with a slash at the start or in the middle matches from the project root. A pattern without a slash (except at the end) matches at any depth. So `HEAD` matches a file `HEAD` in any directory, and `/HEAD` matches only the file at the project root. For a pattern such as `notes/**`, a leading `/` changes nothing.
- The last matching rule wins.
- Negated patterns (`!`) are not supported.
- `strategy` names an executable in `config/dev/merge-strategies/`.
- A pattern that matches a directory, e.g. `scratch/`, applies to every file below it, and later rules cannot override it for those files. Use `scratch/**` to allow later rules to override it.

The candidate files of a project are the files in the project root, except:

- files that a checkout tracks. The remote syncs them.
- `.git` and `.jj` directories.

A rule matches inside a worktree only if the leading components of its pattern match every component of the worktree path. dev compares the components one at a time:

- A literal component must equal the worktree component.
- `*`, `?` and `[...]` match within one component.
- A `**` before the end of the worktree path stops the match.

For a worktree at `project/ws-1`, e.g. a jj workspace of the checkout `grfn`:

| Pattern | Matches inside `project/ws-1` |
| --- | --- |
| `project/ws-1/.env` | Yes |
| `project/*/.tt/workspace` | Yes |
| `project/ws-*/.tt/workspace` | Yes |
| `project/*/**` | Yes |
| `project/**/.tt/workspace` | No: `**` comes before the end of the worktree path |
| `**/.tt/workspace` | No |
| `.tt/workspace` | No: a pattern without a slash has no leading components to compare |

So a broad pattern such as `**` does not reach into a worktree. A checkout at `.` is the exception: every rule applies inside it.

| Path | Tracked | Matched by | Result |
| --- | --- | --- | --- |
| `notes/ideas.md` | Outside checkouts | `notes/**` | Synced with `left-else-right` |
| `notes/todo.md` | Outside checkouts | `notes/todo.md` (last match) | Synced with `concat-dedupe-left` |
| `scratch/big.bin` | Outside checkouts | `scratch/**` | Not synced, no warning |
| `tmp/out.csv` | Outside checkouts | Nothing | Not synced, warning if it differs |
| `grfn/src/main.ts` | Tracked | Nothing | Synced through the remote |
| `grfn/.env` | Ignored by git | `grfn/.env` | Synced with `left` |
| `grfn/node_modules/x` | Ignored by git | Nothing (`**/x` would not match either) | Not synced, warning if it differs |
| `project/ws-1/.tt/workspace` | Ignored, in the worktree `project/ws-1` | `project/*/.tt/workspace` | Not synced, no warning |
| `project/ws-1/.tt/history` | Ignored, in the worktree `project/ws-1` | Nothing | Not synced, warning if it differs |

The clean check forbids untracked files that the VCS does not ignore. So the synced files inside a checkout are files that the VCS ignores.

Prefer narrow rules that name directories or files. A broad rule such as `**` also matches large untracked directories outside checkouts. The plan shows the total size of the synced files, so a broad rule is visible before a sync.

### Project commands for sync

```bash
dev project status --project grfn [--side <side>]
dev project diff --project grfn --left colima-k8s --right fortress-dev [--config-strategy <s>] [--files-strategy <s>] [--state-strategy <s>]
dev project merge --project grfn --left colima-k8s --right fortress-dev [--config-strategy <s>] [--files-strategy <s>] [--state-strategy <s>]
dev project handoff --project grfn --from colima-k8s --to fortress-dev [--dry-run] [--allow <kind>[,<kind>...]]
```

`status` checks whether a handoff from one replica would succeed. It prints these sections:

- `State`: `Running` or `Stopped`.
- `Startup hook` (only for a running container): `None` without a startup hook, `Running` while it runs, `OK`, or `Failed` with the exit status.
- `Ephemeral files`: the files in the home directory that a stop or restart loses. These are files outside the volumes, and files in `~/.local/state` outside the persisted subdirectories and the project state directories. The list holds only files that changed after the container setup, including the files that the startup hook writes. Use it to find tools to persist.
- `Checkouts`: the adapter findings, the worktrees outside the project root, and the `options` findings with the `checkout sync` command that fixes them. An `options` finding does not block a handoff.
- `Untracked files (no project sync rules)`: the untracked files that match no rule.
- `Unmatched state files (no project state rules)`: the project state files that match no rule.
- `Handoff`: `Ready from <side>`, or `Blocked from <side>` with each reason. A running container blocks a handoff.

`status` exits with status 0 when it can report, also if a handoff is blocked. If the checks of the checkouts fail, e.g. because a fetch fails, the `Checkouts` section shows `Check failed` and the reason. `status` then prints the other sections, lists a `check-failed` refusal under `Handoff`, and exits with a non-zero status.

The sync commands print the output of the VCS tools, such as fetch progress, inside the section that runs them. The scan of the files runs in the `Files` section, or in the `Untracked files` section of `status`. This output is indented by 4 spaces, and dimmed if the terminal supports it and `NO_COLOR` is not set.

Example output of `status` for a running project container:

```
State:
  Running
Startup hook:
  OK
Ephemeral files (relative to /Users/tkendrick):
  .local/state/mise/                           3 files
  .config/gh/hosts.yml
Checkouts:
    Fetching from Git remotes: origin
    Nothing changed.
  No issues
Untracked files (no project sync rules):
  tmp/out.csv                                  untracked
Unmatched state files (no project state rules):
  nvim/sidekick/                               2 files differ
Handoff:
  Blocked from colima-k8s/tkendrick
    running              the container is running: run "dev project stop --project grfn"
```

Example output of `diff`:

```
Config:
  Resolved
Checkouts (left, colima-k8s):
    Fetching from Git remotes: origin
  No issues
Checkouts (right, fortress-dev):
    Fetching from Git remotes: origin
  No issues
Files:
    Scanning colima-k8s/tkendrick and fortress-dev/tkendrick
  .pi/agent/sessions/a.jsonl                   left-else-right      write to right
Untracked files (no project sync rules):
  None
State:
    Scanning colima-k8s/tkendrick and fortress-dev/tkendrick
  nvim/shada/main.shada                        left-else-right      write to right
Unmatched state files (no project state rules):
  None
Total:
  2 files to sync, 36.0 KB
```

`merge` reconciles the project config, the untracked files and the project state of two replicas. It does not touch the checkouts: push and fetch through the VCS for those. After the merge, each side runs the sync hooks of its changed worktrees. `diff` prints the plan of a merge and changes nothing. It exits with a non-zero status if a merge would refuse. The `Checkouts` sections of `diff` also list the `options` findings of each side, as in `status`. If the checks of the checkouts fail, `diff` shows `Check failed` in the `Checkouts` section, prints the plan, and exits with a non-zero status. `merge`, `handoff`, backups and `checkout sync` stop at a failed check.

The keys of the project config are resolved first:

- Identical keys: dev uses them.
- A differing key: the merge refuses and prints the difference, unless the flag of the key names a strategy. `--config-strategy` resolves `project`, `--files-strategy` resolves `files`, and `--state-strategy` resolves `state`.
- A missing `state` key counts as an empty list. The result has a `state` key if either side has one.
- dev validates the result, and writes it to both sides.

The strategies work on lines of text. `--config-strategy` receives the `project` key as YAML. `--files-strategy` receives one line per rule:

```
# Large build output
scratch/** exclude  # rebuild with make
grfn/.env left
```

- A comment above a rule becomes a `#` line above the rule line.
- A comment on the same line as a field of the rule becomes `# <comment>` at the end of the rule line.
- A comment after the last rule becomes a `#` line after the last rule line.

`--state-strategy` receives one line per state rule, `<name> <pattern> <strategy>`, and a line `<name>` for an entry without rules:

```
# Command history
nvim /shada/** left-else-right
nvim *.log exclude
mise
```

dev turns the result back into a rule list with the same comment placement. For `state`, the entries keep the order of their first lines, and the lines of one name become the rules of one entry. A comment above the first line of an entry becomes the comment of the entry. `concat-dedupe-*` strategies drop duplicate lines, comment lines included. So a rule of the right side can lose a comment that equals a comment of the left side.

A merge that resolves a differing key rebuilds the document from the resolved keys. The rebuilt document gets the comments of the left document: the comment at the top, and the comments on the `project`, `files` and `state` keys.

A merge that changes the project state names updates the Deployments, and starts the helper pods again so that they mount the merged state directories.

With "last matching rule wins", the order of concatenated rules matters. `concat-dedupe-left` places the left rules first, so the right rules win on overlapping patterns.

`handoff` makes the target replica a copy of the source replica:

1. Check both replicas before any change. The source checkouts must be clean and pushed. If the project exists on the target, the restore must not lose work there: the worktrees that move must be clean, and the moves must not make unpushed commits unreachable. The source config must have all of the target checkouts.
2. Overwrite the target config, the target project Secret and the target SSH keys with the source versions. The same SSH identity then works on every cluster.
3. Create the target volume if it is missing, with the size of the source volume.
4. Restore each checkout on the target from the remote: clone it if it is missing, recreate missing worktrees, and move each worktree to its recorded commit.
5. Sync the untracked files and the project state. Every matched rule uses `left`, except `exclude` rules.
6. Run the sync hooks of the changed worktrees on the target. A change to the project state runs no hook.

The target container stays stopped. `--dry-run` prints the checks and the file plan, and changes nothing. The file plan of a dry run uses the current checkouts of the target, so the real plan can differ.

Typical use: hand off a project to a server, and let an agent run there overnight.

```bash
dev project stop --project grfn
dev project handoff --project grfn --from colima-k8s --to fortress-dev
dev project start --project grfn --context fortress-dev
```

Project handoff does not sync the shared state of the namespace. Use `dev namespace state handoff` for that.

### Override flags

`--allow <kind>[,<kind>...]` overrides refusals of the named kinds. The flag can repeat. Each refusal names its kind. The adapter finding kinds (`unpushed`, `dirty`, `conflicts`) refuse on the source. dev defines these kinds:

| Kind | Meaning |
| --- | --- |
| `external-worktree` | A worktree lies outside the project root |
| `target-loss` | The restore of a target checkout loses work: a worktree that moves is dirty or conflicted, or the move makes unpushed commits unreachable. Moves that are not fast-forwards are reported, and do not refuse |
| `checkout-removal` | The handoff removes a checkout from the target config. Its files become untracked files |
| `rename` | A project backup is restored under another project name. The new project shares the SSH identity and the project Secret of the original project |

With `--allow unpushed`, the restore moves a git branch to its remote-tracking branch, and leaves a worktree without a pushed commit unchanged.

### Helper pods

A helper pod runs sync work for a stopped project. It has the image, the project volume, the Secrets and the SSH identity of the project container. It also mounts the project state directories. It has no engine sidecar, no cache volume, no state volume of the namespace and no cluster access, and it runs no SSH server. `dev` deletes the helper pod when the command exits.

`status`, `diff` and the checkout commands run in the project container if it runs, and in a helper pod otherwise.

### Risks

- State handoff and state merge run while project containers run. They can copy a state file while a tool writes it.
- A project container can start during a handoff or project merge, e.g. from a second terminal. No lock prevents this.
- A merge has no base state. A file deleted on one side returns, unless a strategy deletes it.
- A merge writes the files that it merges, including secret files such as `.env`, to a private temporary directory on the local machine. A killed process can leave it behind.
- Several project containers write the state volume at the same time. Tools without file locks can damage their files.

## Backup and restore

Backups archive, while handoffs synchronize. There are two kinds of backup.

A namespace backup holds the data that all projects share:

- the shared state files that the state rules match, except `exclude` rules
- the `dev-env` and `dev-plugins` Secrets
- the Secrets that `dev namespace env mount` added, and the list of mounted Secrets
- the CA certificate entries. A Secret entry holds only the namespace, the name and the key of its Secret. A file entry holds its certificates.

```bash
dev namespace backup create                # write ./dev-backup-<namespace>-<context>-<time>.tar.gz
dev namespace backup restore dev-backup-tkendrick-colima-k8s-20250101T120000Z.tar.gz
```

`exclude` rules mark state that belongs to one namespace, such as the sshd host key and login tokens. So a namespace backup does not copy this state to another namespace.

`dev namespace backup create` and `dev namespace backup restore` run a state handoff, with the backup as one side (see [State commands](#state-commands)). They print the plan of the handoff.

`dev namespace backup restore` replaces the shared state files and these Secrets:

- It writes the state files of the backup.
- It deletes the state files that a rule other than `exclude` matches, if the backup does not have them.
- It keeps the files that `exclude` rules match, the files that match no rule, and the directories outside the state config.
- It replaces the CA certificate entries. It copies the certificates of each Secret entry from its Secret on the target cluster. If the Secret does not exist there, it prints a warning, and the containers do not trust that entry.

The target namespace must be set up, and must have a dev image (see `dev image build`). The restore refuses while a project container runs. `--force` stops the running project containers after the confirmation, and starts them again after the restore. It waits 10 seconds for Ctrl+C before it changes data (skip the wait with `--yes`).

A project backup holds a snapshot of one stopped project replica:

- the project config and the project Secret
- the SSH identity and the authorized keys of the project
- the size of the project volume
- the worktree state of each checkout
- the untracked files that the file rules match, except `exclude` rules
- the project state files that the state rules match, except `exclude` rules

```bash
dev project backup create --project grfn [<file>]
dev project backup restore --project grfn <file>
```

A project backup does not hold the checkouts. They must be pushed: `create` runs the source checks of a handoff and accepts `--allow`. `restore` performs the target half of a handoff with the backup as the source: it restores the checkouts from the remote and copies the files and the project state. It runs the sync hooks with `DEV_HOOK_TRIGGER=restore`. If the project exists, `restore` runs the target checks of a handoff and waits 10 seconds for Ctrl+C (skip the wait with `--yes`).

`restore` refuses to restore a backup under another project name, because the new project shares the SSH identity and the project Secret of the original project. Use `--allow rename` to restore it anyway. Rotate the identity afterwards with `dev project ssh-identity rotate`.

`create` does not replace an existing file. Use `--overwrite` to replace it. The backup file contains secret values in plain text. `dev` writes it with mode 600.

The backup file is a gzip tarball with a `manifest.json` that names the format version and the kind of backup. A namespace backup has a `state/` directory and `secrets/<name>.json`, and its manifest holds the CA certificate entries. A project backup has `project.yaml` (the project config), `secret.json`, `ssh-identity.json`, `ssh-authorized-keys.json`, `manifests`, a `files/` directory and a `state/` directory.

## Namespace setup

Run `dev namespace setup` once for each namespace before the other commands:

```bash
dev namespace setup --engine buildkit|docker|host --cluster-access none|namespace|cluster [--node <node>] [--registry-port <port>]
```

The setup does these steps:

1. Check that the namespace has no `dev-settings` ConfigMap, `registry` Deployment, `registry` Service or cluster access resources that `dev` did not create. The setup refuses otherwise, and changes nothing.
2. Create the namespace if it does not exist. Other resources in the namespace stay.
3. Create the service account of the project containers, and bind it to the role of the cluster access level (see [Cluster access](#cluster-access)).
4. Store the engine, the cluster access level, the context name, the node, the registry port and the user name in the `dev-settings` ConfigMap.
5. Start the registry, except with the `host` engine.

The first setup requires `--engine` and `--cluster-access`. A namespace without a stored cluster access level also requires `--cluster-access`. The other commands refuse to run in such a namespace. `--node` is required when the cluster has more than one node. `--registry-port` defaults to 5000.

Run the setup again to change the engine or the cluster access level. Omitted options keep their stored values. The node, the registry port and the context name are fixed after the first setup. To change them, run `dev namespace destroy` and then the setup again.

A running project container keeps its engine until it restarts. The setup prints the `dev project restart` commands that apply new settings.

### Container engines

The engine is the sidecar that serves `docker` commands in the project containers. Each namespace has one engine for all its projects. Choose the engine for each cluster:

| | `buildkit` | `docker` | `host` |
| :-- | :-- | :-- | :-- |
| Sidecar | BuildKit daemon | Docker daemon with built-in BuildKit | Relay to the Docker daemon of the node |
| `docker buildx build --push` | Yes | Yes | No: the namespace has no registry |
| `docker build`, then `docker run` of the result | No: build results stay in the build cache unless pushed | Yes | Yes |
| `docker run`, `docker ps`, `docker compose up` | No: Docker reports that it cannot connect to the daemon | Yes | Yes |
| Pods use built images without the registry | No | No | Yes |
| Bind mounts of project files | Not applicable | Yes, with the project path | Only with `$DEV_PROJECT_NODE_PATH` |
| Containers survive a restart of the project container | Not applicable | No | Yes |
| Multi-platform builds, all cache export backends, tarball output | Yes | Partly. Create a `docker-container` builder for full BuildKit features. | Depends on the daemon of the node |
| Access to the node | Build steps run sandboxed | Code in the project container gets root access to the node | Code in the project container gets root access to the node |
| Cluster requirement | None | None | The node runs Docker as its container runtime, e.g. Colima with Kubernetes |

Use `docker` or `host` on a cluster that you trust, for example a local cluster. Use `buildkit` on a shared or remote cluster.

The `buildkit` and `docker` sidecars run privileged. The difference is the API that the project container reaches. The BuildKit API runs build steps in a sandbox. The Docker API can start a privileged container that mounts the node file system, for example `docker run --privileged -v /:/host`.

With the `docker` engine:

- The project container reaches the daemon through the socket in `DOCKER_HOST`.
- The daemon sees the project root at the same path as the project container. Bind mounts of project files work, for example `docker run -v "$PWD:/src" ...`.
- Containers share the network of the pod. A port that `docker run -p 8080:80` publishes is reachable on `localhost:8080` in the project container, and through `dev project port-forward`.
- The daemon pushes to and pulls from the registry over plain HTTP.
- Containers and build steps get the MTU of the pod network and the DNS options of the pod.
- Images, containers and Docker volumes live in a 100Gi volume that the pod owns. A restart of the project container deletes them.

With the `buildkit` engine, the BuildKit build cache lives in a 100Gi volume that the pod owns. A restart deletes it.

#### The `host` engine

The `host` engine connects the project containers to the Docker daemon that runs the pods of the node. On Colima with Kubernetes, this is also the Docker daemon of the Mac (the `colima-k8s` Docker context). The setup refuses the `host` engine unless the node runs Docker.

The project containers, the Mac and the kubelet share one image store:

- A pod can run an image that a project container built, without a push. The image tag must not be `latest`, so that the kubelet does not pull it.
- `docker ps` on the Mac shows the containers that a project container started, and the reverse.

The daemon runs on the node, not in the pod:

- Containers keep running when the project container restarts or stops.
- A port that `docker run -p 8080:80` publishes is reachable on `$DEV_NODE_IP:8080` in the project container. Colima also forwards it to `localhost:8080` on the Mac.

The namespace has no registry, and the project containers have no `DEV_REGISTRY_PUSH` and `DEV_REGISTRY_PULL`. The daemon of the node stores the dev image as `dev-<namespace>:<tag>` (e.g. `dev-tkendrick:c98a7f7`):

- `dev image build` builds the dev image in the daemon of the node. The daemon keeps its build cache between builds.
- The pods run the dev image with pull policy `Never`. If the node does not have the image, `dev` reports it and stops waiting for the pod.
- `dev image prune` removes the older dev images of the namespace from the node. The daemon refuses to remove an image that a container uses. The prune leaves the build cache of the daemon, because other namespaces and the Mac share it.
- `dev namespace destroy` removes all dev images of the namespace from the node.

To reach the daemon of the node, `dev` starts a relay pod (`dev-docker-relay`) on the node, and forwards a port of `127.0.0.1` on the local machine to it. While the command runs, local processes can use the Docker API of the node on that port, without authentication.

A change between `host` and another engine changes where the dev image lives. The setup forgets the image tag, and removes the dev images from the node when the namespace leaves `host`. Run `dev image build` after the change.

Bind mounts resolve paths on the node, not in the project container. `$PWD` in a project container is a path under the home directory, and Colima mounts the home directory of the Mac at the same path. A bind mount of `$PWD` therefore mounts a directory of the Mac:

```bash
docker run -v "$PWD:/src" alpine ls /src                        # wrong: a directory of the Mac
docker run -v "$DEV_PROJECT_NODE_PATH:/src" alpine ls /src       # the project root
```

If the directory does not exist on the Mac, Docker creates it there. Compose files need `${DEV_PROJECT_NODE_PATH}` instead of relative paths.

`DEV_PROJECT_NODE_PATH` is the directory of the node that the kubelet mounts at the project root. It changes when the project container restarts. A container that mounts it loses the project files if it starts again after a restart of the project container.

The relay sidecar runs as root, without privileges. It mounts the Docker socket of the node.

Print the sidecar logs with `dev project logs --project <name> --container buildkitd`, `--container dockerd` or `--container docker-proxy`.

### Cluster access

The cluster access level decides what `kubectl` can do in the project containers. Each namespace has one level for all its projects.

| Level | Role | Scope |
| --- | --- | --- |
| `none` | None | `kubectl` requests fail with `Forbidden` |
| `namespace` | `admin` | The namespace of the project containers |
| `cluster` | `cluster-admin` | The whole cluster |

The project containers run as the service account `dev-project`. The setup binds it to the role of the level:

- `namespace`: the RoleBinding `dev-project` in the namespace.
- `cluster`: the ClusterRoleBinding `dev-<namespace>-project`.

The setup deletes the binding of the previous level. Kubernetes checks the bindings on each request, so a running project container gets the new access at once. Helper pods run as the `default` service account and get no access.

The binding of the `cluster` level requires `cluster-admin` access for the user who runs the setup.

With `namespace` or `cluster`, each project container gets `~/.kube/config` when it starts. The kubeconfig has one context:

- The name of the context is the context name of the first setup, e.g. `colima-k8s`. So the side names of the sync commands also work in the project container.
- The context reaches the Kubernetes API with the service account token. `kubectl` reads each rotated token from the token file.
- The context selects the namespace of the project container.

With `none`, the project container gets no kubeconfig. A change to or from `none` adds or removes the kubeconfig at the next restart. The setup prints the `dev project restart` commands.

Example: give the project containers of `tkendrick` the same access as the Mac.

```bash
dev namespace setup --cluster-access cluster
dev project restart --project grfn                  # the command that the setup prints
ssh grfn.tkendrick.colima-k8s.k8s kubectl get nodes
```

Use `cluster` on a cluster that you trust, for example a local cluster. With the `docker` and `host` engines, code in the project container already gets root access to the node. Use `none` or `namespace` on a shared or remote cluster.

## Namespace commands

```bash
dev namespace setup     # store the settings and start the registry
dev namespace status    # settings, projects, state volume and dev image tags
dev namespace reset     # delete all projects, the state volume, and the env and plugin secrets
dev namespace destroy   # also delete the registry, the cluster access and the settings
```

With the `host` engine, the namespace has no registry. `dev namespace status` lists the dev image tags on the node, and `dev namespace destroy` removes the dev images of the namespace from the node.

Both commands remove the SSH host entries of the projects. `dev namespace reset` keeps mounted Secrets that `dev` did not create, for example a Secret that another tool manages. It also keeps the registry, the cluster access, the CA certificates and the settings. `dev namespace destroy` deletes only the registry that `dev` created. It also deletes the service account of the project containers and its bindings, including the ClusterRoleBinding outside the namespace, and the CA certificates. Both commands delete the SSH keys of the projects together with the projects.

`dev namespace reset` and `dev namespace destroy` wait 10 seconds before they delete data. Press Ctrl+C to abort. Use `--yes` to skip the wait.

## Images

This section applies to the `buildkit` and `docker` engines. With the `host` engine, the namespace has no registry. See [The `host` engine](#the-host-engine).

Each namespace has an image registry. The registry runs on the network of the node. The node pulls from it on `localhost`, without registry configuration.

- Push images to `$DEV_REGISTRY_PUSH` (e.g. `registry.tkendrick.svc:5000/app:1.0`).
- Refer to the same images in pod specs as `$DEV_REGISTRY_PULL` (e.g. `localhost:5000/app:1.0`).

For example, inside a project container:

```bash
docker buildx build --tag "$DEV_REGISTRY_PUSH/app:1.0" --push .
```

With the `docker` engine, `docker push "$DEV_REGISTRY_PUSH/app:1.0"` also works.

Pods that use these images must run on the same node as the registry.

The registry keeps its images in temporary storage. A registry restart loses the images. Run `dev image build` again to restore them. `dev namespace setup` applies changes to the registry manifests. Print the registry logs with `dev registry logs [--follow]`.

### Prune old dev images

With the `host` engine, a prune removes the older dev images of the namespace from the node instead. See [The `host` engine](#the-host-engine).

Each `dev image build` pushes a new tag of the dev image. The registry keeps the older tags until it restarts, and they use space on the node disk. A prune removes them:

```bash
dev image prune --dry-run   # print the tags that a prune removes
dev image prune
dev image build --prune     # build, then prune
```

A prune keeps these tags of the dev image:

- the tag of the last build
- the tags that the project Deployments run, so that a restarted project container can pull its image

A prune does these steps:

1. Remove the other tags of the dev image from the registry.
2. Run the registry garbage collection. It deletes the manifests that have no tag, and then the layers that no manifest uses.

The garbage collection applies to all repositories in the registry. It deletes untagged manifests of your own images too.

Do not prune while an image push to the registry runs, for example a `docker buildx build --push` in a project container. The garbage collection can delete the layers of an image that is not complete, and the image is then damaged.

A prune does not remove images that the node pulled from the registry. The kubelet deletes unused images from the node when the node disk is almost full.

The registry configuration has no layer metadata cache. The cache keeps deleted layers in memory, and a later push then skips the upload of those layers.

## Dev Containers

The image declares Dev Container metadata, so a project can use it as a base image:

```jsonc
// .devcontainer/devcontainer.json
{
  "image": "localhost:5000/dev:<tag>"
}
```

With the `host` engine, the image is `dev-<namespace>:<tag>` in the Docker daemon of the node.

When a Dev Container starts, it registers the dotfiles configuration in the home directory. It does not start the SSH server.

## Development

- `bin/dev` parses the arguments and sources the libraries in `lib/dev/`.
- `lib/dev/pod.sh` holds the commands that run in a project container or a helper pod. `dev` sends it with each `kubectl exec`, so the pod runs the same version as the local machine. The VCS adapters run from the dotfiles in the image.
- `tests/dev/run [<pattern>]` tests the strategies, the rule matching, the config validation, the VCS adapters and the merge engine. It uses local directories as sides, and needs no cluster.
- `zsh-completions/_dev` completes the commands, the options, the project names and the sides.

## Limitations

- File names that contain the ASCII control characters 0x1E or 0x1F cannot sync. A scan refuses them.
- A project container loses tools that `mise use` adds when it restarts. Add the tools to `config/mise/mise.toml` and run `dev image build` instead.
- A project container loses nvim plugins, Mason packages and tree-sitter parsers that nvim installs or updates at runtime when it restarts. Change the nvim config or `lazy-lock.json` and run `dev image build` instead.
- A project container loses the caches in `~/.cache` when it restarts.
- The shutdown hook does not run if the project container crashes, if the kernel kills it for lack of memory, or if the node fails. The shutdown hook gets less than 60 seconds.
- The `sandbox` command has no effect on Linux. It runs the command without restrictions.
