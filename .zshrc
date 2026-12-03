# Record shell startup begin time for overall timing
if [[ -n "$DOTFILES_DEBUG" ]]; then
    zmodload zsh/datetime
    _DOTFILES_START=$EPOCHREALTIME
fi

# Keep the command history in the XDG state directory
export HISTFILE="${XDG_STATE_HOME:-$HOME/.local/state}/zsh/history"
[[ -d "${HISTFILE:h}" ]] || mkdir -p "${HISTFILE:h}"

# Increase command history limit and ignore duplicates
export HISTSIZE=1000000
export SAVEHIST=1000000
setopt HIST_EXPIRE_DUPS_FIRST
setopt HIST_IGNORE_DUPS
setopt HIST_IGNORE_ALL_DUPS
setopt HIST_IGNORE_SPACE
setopt HIST_FIND_NO_DUPS
setopt HIST_SAVE_NO_DUPS
setopt HIST_REDUCE_BLANKS
setopt HIST_VERIFY
setopt HIST_BEEP

# Get the directory of the current script
PACKAGE_ROOT="${0:a:h}"

ZSH_FPATH_PATH="$PACKAGE_ROOT/zsh-fpath"
ZSH_PLUGINS_PATH="$PACKAGE_ROOT/zsh-plugins"
ZSH_PROMPTS_PATH="$PACKAGE_ROOT/zsh-prompts"
ZSH_COMPLETIONS_PATH="$PACKAGE_ROOT/zsh-completions"
ZSH_SYNTAX_HIGHLIGHTING_PATH="$PACKAGE_ROOT/zsh-syntax-highlighting"

# Name of the current operating system (e.g. "darwin", "linux")
DOTFILES_OS="${OSTYPE%%[0-9-]*}"

# Helpers: list the files of a directory that apply to the current operating system
source "$PACKAGE_ROOT/lib/files.zsh"

# Helper: source a .zsh file, logging to stderr if DOTFILES_DEBUG is set
load_module() {
    local file="$1"
    if [[ -n "$DOTFILES_DEBUG" ]]; then
        zmodload zsh/datetime
        local label="${file:t}"
        echo "[dotfiles] sourcing ${label}…" >&2
        local _start=$EPOCHREALTIME
        source "$file"
        local _elapsed
        printf -v _elapsed "%d" "$(( ($EPOCHREALTIME - _start) * 1000 ))"
        echo "[dotfiles] sourced ${label} in ${_elapsed}ms" >&2
    else
        source "$file"
    fi
}

# Helper: register a lazy-loaded completion for a command.
# On first Tab press, runs <gen> to install the real completion function.
load_completions() {
    local cmd="$1" gen="$2"
    if [[ -n "$DOTFILES_DEBUG" ]]; then
        echo "[dotfiles] registering completions for ${cmd}…" >&2
    fi
    eval "__lazy_${cmd}() {
        unfunction __lazy_${cmd}
        source <(${gen})
        compdef \${_comps[${cmd}]} ${cmd}
        \${_comps[${cmd}]} \"\$@\"
    }"
    compdef "__lazy_${cmd}" "${cmd}"
}

# Helper: append the existing directories listed in a .fpath file to _fpath_dirs
load_fpath() {
    local file="$1"
    if [[ -n "$DOTFILES_DEBUG" ]]; then
        echo "[dotfiles] sourcing ${file:t}…" >&2
    fi
    local line
    for line in "${(@f)$(<"$file")}"; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ -d "$line" ]]; then
            _fpath_dirs+=("$line")
        elif [[ -n "$DOTFILES_DEBUG" ]]; then
            echo "[dotfiles] skipping missing fpath entry ${line}" >&2
        fi
    done
}

# Enable custom zsh completions, followed by additional completion directories
typeset -a _fpath_dirs=()
dotfiles_os_files "$ZSH_FPATH_PATH" fpath
for config in "${reply[@]}"; do
    load_fpath "$config"
done
fpath=("$ZSH_COMPLETIONS_PATH" "${_fpath_dirs[@]}" "${fpath[@]}")
unset _fpath_dirs

# Activate shell completions
autoload bashcompinit && bashcompinit
autoload -Uz compinit
ZSH_COMPDUMP="${XDG_CACHE_HOME:-$HOME/.cache}/zsh/zcompdump"
[[ -d "${ZSH_COMPDUMP:h}" ]] || mkdir -p "${ZSH_COMPDUMP:h}"
if [[ -n $ZSH_COMPDUMP(#qN.mh+24) ]]; then
    compinit -d "$ZSH_COMPDUMP"
else
    compinit -C -d "$ZSH_COMPDUMP"
fi

# Load shell plugins
dotfiles_os_files "$ZSH_PLUGINS_PATH" zsh
for plugin in "${reply[@]}"; do
    load_module "$plugin"
done

# Load custom shell prompt modifiers
_PROMPT_BASE="${PROMPT}"
_PROMPT_MODIFIER_FNS=()

# Load custom prompt plugins, sorted by filename ignoring any leading dot
local -a _prompt_plugin_paths=()
local _prompt_file
for _prompt_file in "$ZSH_PROMPTS_PATH"/*.zsh(ND); do
    dotfiles_is_current_os_file "$_prompt_file" || continue
    _prompt_plugin_paths+=("${${_prompt_file:t}#.}"$'\1'"$_prompt_file")
done
local _prompt_plugin
for _prompt_plugin in "${(@o)_prompt_plugin_paths}"; do
    local prompt_plugin="${_prompt_plugin#*$'\1'}"
    load_module "$prompt_plugin"
    # Derive function name: .04-aws-session.darwin.zsh -> _prompt_aws_session
    local _fn_name="${${${_prompt_plugin%%$'\1'*}%.zsh}%.${DOTFILES_OS}}"
    _fn_name="${_fn_name#*([0-9])-}"  # strip ordinal prefix (e.g. 00-)
    _fn_name="${_fn_name//-/_}"       # convert hyphens to underscores
    _fn_name="_prompt_${_fn_name}"
    _PROMPT_MODIFIER_FNS+=("$_fn_name")
done

_hook_precmd_prompt() {
    _DOTFILES_PROMPT_LAST_EXIT_CODE=$?
    local _p="$_PROMPT_BASE"
    for _fn in "${_PROMPT_MODIFIER_FNS[@]}"; do
        if (( $+functions[$_fn] )); then
            _p="$("$_fn" "$_p")"
        fi
    done
    PROMPT="$_p"
}

autoload -Uz add-zsh-hook
add-zsh-hook precmd _hook_precmd_prompt

# Enable custom syntax highlighting
dotfiles_os_files "$ZSH_SYNTAX_HIGHLIGHTING_PATH" zsh
for plugin in "${reply[@]}"; do
    load_module "$plugin"
done

# Log overall startup time
if [[ -n "$DOTFILES_DEBUG" && -n "$_DOTFILES_START" ]]; then
    typeset -i _total=$(( ($EPOCHREALTIME - _DOTFILES_START) * 1000 ))
    echo "[dotfiles] startup time: ${_total}ms" >&2
    unset _DOTFILES_START _total
fi
