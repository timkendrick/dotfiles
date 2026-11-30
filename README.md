# dotfiles

## Installation

Clone the repository to your `.config` directory and initialize submodules:

```bash
mkdir -p ~/.config
git clone https://github.com/timkendrick/dotfiles.git ~/.config/dotfiles && cd "$_"
git submodule update --init
```

Run the install script:

```bash
scripts/install
```

…or to see what it would do without making any changes:

```bash
scripts/install --dry-run
```

See [./docs/install.md](./docs/install.md) for more details.

## Environment files

Every zsh loads environment variables from these sources, also non-interactive shells such as the commands that `ssh` runs. A later source overrides an earlier one.

1. `zsh-env/*.env`: the environment variables of the dotfiles.
2. The directories in `DOTFILES_ENV_DIRS`, separated by `:`. Each file in these directories holds one variable: the file name is the name, and the file content is the value, as written.
3. `zsh-path/*.env`: the directories to add to `PATH`.

The dotfiles `.zshenv` loads the sources, and the install script sources it from `~/.zshenv`. Login shells load the sources again from `.zprofile`, because on macOS `/etc/zprofile` runs `path_helper`, which moves the system directories in front of the `zsh-path` directories. `PATH` keeps only the first occurrence of each directory.

Hidden files (e.g. `zsh-env/.gitlab.env`) hold secrets. Git ignores them, and the `sandbox` command denies reading them. A file named `<name>.darwin.env` or `<name>.linux.env` applies only to that operating system. The files load in name order.

### Rules of each directory

| Directory | Expansions can read | Lines can assign |
| --- | --- | --- |
| `zsh-env` | `HOME`, `DOTFILES_PATH` and the variables that earlier lines assign | any variable except the zsh special variables (e.g. `HOME`, `PATH` or `IFS`) |
| `zsh-path` | all shell parameters | only `PATH` |

The shell skips a line that breaks these rules. For example, this file adds the `tt` command to `PATH` only if `zsh-env/.env` sets `DOTFILES_TT_PATH`:

```bash
# zsh-path/tt.env
PATH="$PATH${DOTFILES_TT_PATH:+:$DOTFILES_TT_PATH}"
```

### Format of the .env files

Each line of a `.env` file has one of these forms:

```bash
# A comment line
NAME=value
NAME="value"
NAME='value'
```

- Blank lines and lines that start with `#` are ignored.
- Quotes count only if one pair of matching quotes encloses the whole value. Other quotes are part of the value.
- Other lines are invalid: for example `export NAME=value`, `NAME=value # comment`, or a line without `=`. The shell skips them. Interactive shells print a warning for each skipped line.

Quotes and backslashes work as in a POSIX shell, with one addition:

| Value | Backslash | Expansions |
| --- | --- | --- |
| `'...'` | Stays as written | None: the value stays as written |
| `"..."` | `\$`, `\\`, `\"` and `` \` `` give the second character. `\n` gives a newline. Other backslashes stay. | Yes |
| Unquoted | Gives the next character, e.g. `a\ b` gives `a b` | Yes |

`\n` is the addition: a POSIX shell keeps `\n` in double quotes as written.

These POSIX parameter expansions are supported. `word` and `pattern` can contain expansions too.

| Expansion | Result |
| --- | --- |
| `$NAME`, `${NAME}` | The value of `NAME`. An unset variable gives an empty string. |
| `${#NAME}` | The length of the value |
| `${NAME:-word}`, `${NAME-word}` | `word` if `NAME` is unset or empty (`:-`), or unset (`-`) |
| `${NAME:+word}`, `${NAME+word}` | `word` if `NAME` is set and not empty (`:+`), or set (`+`) |
| `${NAME#pattern}`, `${NAME##pattern}` | The value without the shortest (`#`) or longest (`##`) prefix that matches `pattern` |
| `${NAME%pattern}`, `${NAME%%pattern}` | The value without the shortest (`%`) or longest (`%%`) suffix that matches `pattern` |

- `${NAME:=word}`, `${NAME=word}`, `${NAME:?word}` and `${NAME?word}` are not supported. The shell skips their lines.
- Other syntax stays as written, for example `$(command)`, backquotes, `$1` or `~`. Nothing runs.

For example, with `HOME=/home/me`:

| Line | Value |
| --- | --- |
| `CONFIG=$HOME/.config` | `/home/me/.config` |
| `LABEL="${USER_LABEL:-default}"` | `default`, if `USER_LABEL` is unset or empty |
| `LITERAL='$HOME'` | `$HOME` |
| `ESCAPED="cost: \$5"` | `cost: $5` |
| `TWO_LINES="first\nsecond"` | `first` and `second` on two lines |

## Dev container

Set up the namespace and build the dev container image in the current `kubectl` cluster:

```bash
dev namespace setup --engine buildkit --cluster-access none --node <node>
dev image build
```

Persist local hidden env files to the dev containers:

```bash
dev namespace env import ./zsh-env/.*.env
```

Persist local hidden install plugins to the dev containers:

```bash
dev namespace config plugins sync ./scripts/install.d/.*.sh
```

Create a project with its own volume, and start its dev container:

```bash
dev project create --project <name> --storage 50Gi
dev project start --project <name>
```

Open a shell in the project root:

```bash
dev project shell --project <name>
```

Restart the dev container of a project (e.g. to apply changed install plugins):

```bash
dev project restart --project <name>
```

Remove older dev images from the registry, or from the node with the `host` engine (or run `dev image build --prune`):

```bash
dev image prune
```

Stop the dev container of a project (keeps the project volume and config):

```bash
dev project stop --project <name>
```

See [./docs/dev.md](./docs/dev.md) for more details.
