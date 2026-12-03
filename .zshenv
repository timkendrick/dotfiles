# Load the environment of the dotfiles in every zsh, including non-interactive shells (e.g. the commands
# that ssh runs). See README.md for the format of the .env files.
# Sources, in order (a later source overrides an earlier one):
#   - zsh-env/*.env, including the hidden secret files. Expansions read HOME and DOTFILES_PATH.
#   - the directories in DOTFILES_ENV_DIRS: one file per variable, with the file content as the value
#   - zsh-path/*.env, which can assign only PATH. Expansions read all shell parameters.
# No source can assign a zsh special variable (e.g. HOME or IFS), except PATH in zsh-path.
# Files that cannot be read (e.g. the secret files in the sandbox) are skipped. Interactive shells print
# a warning for each skipped line. Other shells stay silent, because their output can belong to another
# program.

typeset -U path PATH

_dotfiles_debug_files() {
    [[ -n "${DOTFILES_DEBUG:-}" ]] || return 0
    local file
    for file in "$@"; do
        print -u2 -r -- "[dotfiles] loading ${file:t}…"
    done
}

_dotfiles_warn() {
    [[ ! -o interactive ]] || print -u2 -r -- "[dotfiles] $1"
}

_dotfiles_env_lookup() {
    (( ${+_dotfiles_env_readable[$1]} )) || return 1
    REPLY="${_dotfiles_env_readable[$1]}"
}

_dotfiles_path_lookup() {
    (( ${+parameters[$1]} )) || return 1
    REPLY="${(P)1}"
}

# Usage: _dotfiles_export <name> <value> <location>
_dotfiles_export() {
    if [[ "${parameters[$1]-}" == *special* ]]; then
        _dotfiles_warn "$3: skipped $1: the dotfiles cannot assign zsh special variables"
        return
    fi
    export "$1=$2"
}

# Usage: _dotfiles_export_path <name> <value> <location>
_dotfiles_export_path() {
    if [[ "$1" != PATH ]]; then
        _dotfiles_warn "$3: skipped $1: zsh-path files can assign only PATH"
        return
    fi
    export PATH="$2"
}

() {
    emulate -L zsh
    zmodload zsh/parameter
    local _dotfiles_root="${${(%):-%x}:a:h}"
    export DOTFILES_PATH="$_dotfiles_root"
    source "$_dotfiles_root/lib/files.zsh"
    source "$_dotfiles_root/lib/envfile.zsh"

    local -A _dotfiles_env_readable=(HOME "$HOME" DOTFILES_PATH "$DOTFILES_PATH")
    local _dotfiles_dir _dotfiles_file

    dotfiles_os_files "$_dotfiles_root/zsh-env" env
    _dotfiles_debug_files "${reply[@]}"
    envfile_parse -s -l _dotfiles_env_lookup -e _dotfiles_warn -a _dotfiles_export -- "${reply[@]}"

    for _dotfiles_dir in ${(s.:.)DOTFILES_ENV_DIRS-}; do
        [[ -d "$_dotfiles_dir" ]] || continue
        _dotfiles_debug_files "$_dotfiles_dir"
        for _dotfiles_file in "$_dotfiles_dir"/*(N-.); do
            [[ "${_dotfiles_file:t}" =~ '^[A-Za-z_][A-Za-z0-9_]*$' ]] || continue
            envfile_read_file "$_dotfiles_file" || continue
            _dotfiles_export "${_dotfiles_file:t}" "$REPLY" "$_dotfiles_file"
        done
    done

    dotfiles_os_files "$_dotfiles_root/zsh-path" env
    _dotfiles_debug_files "${reply[@]}"
    envfile_parse -l _dotfiles_path_lookup -e _dotfiles_warn -a _dotfiles_export_path -- "${reply[@]}"
}

unfunction -m 'envfile_*' '_envfile_*' 'dotfiles_*' '_dotfiles_*'
