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

Every zsh loads the environment variables in `zsh-env/*.env`, also non-interactive shells such as the commands that `ssh` runs. The dotfiles `.zshenv` loads them, and the install script sources it from `~/.zshenv`.

Hidden files (e.g. `zsh-env/.gitlab.env`) hold secrets. Git ignores them, and the `sandbox` command denies reading them. A file named `<name>.darwin.env` or `<name>.linux.env` applies only to that operating system.

Each line of a `.env` file has one of these forms:

```bash
# A comment line
KEY=value
KEY="value"
KEY='value'
```

- Blank lines and lines that start with `#` are ignored.
- One pair of matching quotes around the whole value is removed. There are no escape sequences, and the value keeps everything else, including spaces and quotes.
- `$HOME` and `${HOME}` become the home directory, anywhere in the value, also inside quotes. `$HOME` is replaced only if the next character cannot continue a variable name, so `$HOMEDIR` stays as written.
- Nothing else expands: no other variables, and no `~`.
- Other lines are invalid: for example `export KEY=value`, `KEY=value # comment`, or a line without `=`. The shell skips them. Interactive shells print a warning for each invalid line.

## The envfile command

`envfile` prints the variables that `.env` files assign. Expansions read only the variables that `--env` sets and the variables that earlier lines assign.

```bash
envfile --env HOME="$HOME" zsh-env/herdr.env             # export NAME='value' lines (default)
envfile --format nul zsh-env/editor.env                  # NAME=value entries, each followed by NUL
envfile --format envfile zsh-env/editor.env              # NAME="value" lines in the .env format
envfile --no-expand zsh-env/.gitlab.env                  # refuse all expansions
```

A variable that the files assign more than once appears once for each assignment, and the last one wins. `envfile` reports each skipped line on stderr as `<file>:<line>: <message>`, and exits with status 1 after it prints the other assignments.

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
- Other lines are invalid: for example `export NAME=value`, `NAME=value # comment`, or a line without `=`. `envfile` skips them.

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

- `${NAME:=word}`, `${NAME=word}`, `${NAME:?word}` and `${NAME?word}` are not supported. `envfile` skips their lines.
- Other syntax stays as written, for example `$(command)`, backquotes, `$1` or `~`. Nothing runs.

For example, with `HOME=/home/me`:

| Line | Value |
| --- | --- |
| `CONFIG=$HOME/.config` | `/home/me/.config` |
| `LABEL="${USER_LABEL:-default}"` | `default`, if `USER_LABEL` is unset or empty |
| `LITERAL='$HOME'` | `$HOME` |
| `ESCAPED="cost: \$5"` | `cost: $5` |
| `TWO_LINES="first\nsecond"` | `first` and `second` on two lines |
