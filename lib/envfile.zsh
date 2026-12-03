# Parser of .env files (see README.md for the format)
# envfile_parse reports each assignment to a callback. It applies no rules about the names that a file
# can assign: the caller decides what to do with each assignment.

# Set REPLY to the contents of a file without trailing newlines, or return 1 if it cannot be read
envfile_read_file() {
    emulate -L zsh
    local _envfile_fd
    { exec {_envfile_fd}<"$1" } 2>/dev/null || return 1
    exec {_envfile_fd}<&-
    REPLY="$(<"$1")"
}

# Parse .env files, in order
# Usage: envfile_parse [-n] [-s] [-l <lookup>] [-e <error>] -a <assign> [--] <file>...
#   -a <assign>  Call <assign> <name> <value> <file>:<line> for each assignment
#   -l <lookup>  Call <lookup> <name> to read a variable that no earlier line assigned. The function
#                sets REPLY, or returns 1 if the variable is unset. Without -l, such variables are unset.
#   -e <error>   Call <error> <message> for each skipped line and each file that cannot be read
#   -n           Skip each line that contains an expansion
#   -s           Skip the files that cannot be read without an error
# Return 1 if a line was skipped or a file could not be read.
envfile_parse() {
    emulate -L zsh
    local -A _envfile_options
    zparseopts -D -F -A _envfile_options a: l: e: n s || return 1
    [[ "${1:-}" != -- ]] || shift
    local _envfile_assign="${_envfile_options[-a]-}"
    local _envfile_lookup="${_envfile_options[-l]-}"
    local _envfile_error="${_envfile_options[-e]-}"
    local _envfile_no_expand="${+_envfile_options[-n]}"
    local _envfile_skip_unreadable="${+_envfile_options[-s]}"
    local -A _envfile_vars
    local _envfile_status=0 _envfile_file _envfile_line _envfile_number _envfile_name
    local _envfile_src _envfile_pos _envfile_failure
    for _envfile_file in "$@"; do
        if ! envfile_read_file "$_envfile_file"; then
            (( _envfile_skip_unreadable )) && continue
            _envfile_report "$_envfile_file: cannot read the file"
            _envfile_status=1
            continue
        fi
        _envfile_number=0
        for _envfile_line in "${(@f)REPLY}"; do
            _envfile_number=$(( _envfile_number + 1 ))
            [[ -n "${_envfile_line//[[:space:]]/}" && "$_envfile_line" != \#* ]] || continue
            _envfile_name="${_envfile_line%%=*}"
            if [[ "$_envfile_line" != *=* || ! "$_envfile_name" =~ '^[A-Za-z_][A-Za-z0-9_]*$' ]]; then
                _envfile_report "$_envfile_file:$_envfile_number: skipped invalid line (expected NAME=value)"
                _envfile_status=1
                continue
            fi
            if ! _envfile_value "${_envfile_line#*=}"; then
                _envfile_report "$_envfile_file:$_envfile_number: skipped $_envfile_name: $_envfile_failure"
                _envfile_status=1
                continue
            fi
            _envfile_vars[$_envfile_name]="$REPLY"
            "$_envfile_assign" "$_envfile_name" "$REPLY" "$_envfile_file:$_envfile_number"
        done
    done
    return "$_envfile_status"
}

_envfile_report() {
    [[ -z "$_envfile_error" ]] || "$_envfile_error" "$1"
}

# Set REPLY to the value of a variable, or to an empty string and return 1 if it is unset
_envfile_get() {
    if (( ${+_envfile_vars[$1]} )); then
        REPLY="${_envfile_vars[$1]}"
        return 0
    fi
    if [[ -n "$_envfile_lookup" ]] && "$_envfile_lookup" "$1"; then
        return 0
    fi
    REPLY=""
    return 1
}

# Set REPLY to the value of the right-hand side of a line, or set _envfile_failure and return 1
_envfile_value() {
    local _envfile_text="$1"
    if (( ${#_envfile_text} >= 2 )) && [[ "$_envfile_text" == \'*\' ]]; then
        REPLY="${_envfile_text:1:-1}"
        return 0
    fi
    local _envfile_mode=unquoted
    if (( ${#_envfile_text} >= 2 )) && [[ "$_envfile_text" == \"*\" ]]; then
        _envfile_mode=double
        _envfile_text="${_envfile_text:1:-1}"
    fi
    if [[ "$_envfile_text" != *[\$\\]* ]]; then
        REPLY="$_envfile_text"
        return 0
    fi
    _envfile_src="$_envfile_text"
    _envfile_pos=1
    _envfile_word "$_envfile_mode" 0 0
}

# Set REPLY to the word that starts at _envfile_pos, and advance _envfile_pos past it
# Usage: _envfile_word <double|unquoted> <braced> <pattern>
# A braced word ends before an unescaped }. A pattern word is a zsh pattern with the meaning of a POSIX
# pattern: escaped characters match themselves.
_envfile_word() {
    local _envfile_mode="$1" _envfile_braced="$2" _envfile_pattern="$3"
    local _envfile_out="" _envfile_active="" _envfile_char _envfile_next
    while (( _envfile_pos <= ${#_envfile_src} )); do
        _envfile_char="${_envfile_src[_envfile_pos]}"
        if (( _envfile_braced )) && [[ "$_envfile_char" == "}" ]]; then
            _envfile_glob_append
            REPLY="$_envfile_out"
            return 0
        fi
        if [[ "$_envfile_char" == '$' ]]; then
            _envfile_dollar "$_envfile_mode" || return 1
            _envfile_active+="$REPLY"
            continue
        fi
        if [[ "$_envfile_char" != '\' ]]; then
            _envfile_active+="$_envfile_char"
            _envfile_pos=$(( _envfile_pos + 1 ))
            continue
        fi
        _envfile_next="${_envfile_src[_envfile_pos + 1]}"
        if (( _envfile_pos == ${#_envfile_src} )); then
            _envfile_next='\'
            _envfile_pos=$(( _envfile_pos + 1 ))
        elif [[ "$_envfile_mode" == unquoted || "$_envfile_next" == ['$\"`'] ]] || { (( _envfile_braced )) && [[ "$_envfile_next" == "}" ]] }; then
            _envfile_pos=$(( _envfile_pos + 2 ))
        elif [[ "$_envfile_next" == n ]]; then
            _envfile_next=$'\n'
            _envfile_pos=$(( _envfile_pos + 2 ))
        else
            _envfile_next='\'
            _envfile_pos=$(( _envfile_pos + 1 ))
        fi
        _envfile_glob_append
        if (( _envfile_pattern )); then
            _envfile_out+="${(b)_envfile_next}"
        else
            _envfile_out+="$_envfile_next"
        fi
    done
    if (( _envfile_braced )); then
        _envfile_failure='missing } in ${...}'
        return 1
    fi
    _envfile_glob_append
    REPLY="$_envfile_out"
}

# Append the pending text of _envfile_word to its result, as a pattern if the word is a pattern
_envfile_glob_append() {
    if (( _envfile_pattern )); then
        _envfile_glob "$_envfile_active"
        _envfile_out+="$REPLY"
    else
        _envfile_out+="$_envfile_active"
    fi
    _envfile_active=""
}

# Set REPLY to a zsh pattern that matches what a POSIX pattern matches: *, ? and [...] keep their
# meaning, and all other characters match themselves.
_envfile_glob() {
    local _envfile_text="$1" _envfile_result="" _envfile_index=1 _envfile_end _envfile_char
    while (( _envfile_index <= ${#_envfile_text} )); do
        _envfile_char="${_envfile_text[_envfile_index]}"
        if [[ "$_envfile_char" == [*?] ]]; then
            _envfile_result+="$_envfile_char"
        elif [[ "$_envfile_char" == "[" ]]; then
            _envfile_end=$(( _envfile_index + 1 ))
            [[ "${_envfile_text[_envfile_end]}" != [!^] ]] || _envfile_end=$(( _envfile_end + 1 ))
            [[ "${_envfile_text[_envfile_end]}" != "]" ]] || _envfile_end=$(( _envfile_end + 1 ))
            while (( _envfile_end <= ${#_envfile_text} )) && [[ "${_envfile_text[_envfile_end]}" != "]" ]]; do
                _envfile_end=$(( _envfile_end + 1 ))
            done
            if (( _envfile_end <= ${#_envfile_text} )); then
                _envfile_result+="${_envfile_text[_envfile_index,_envfile_end]}"
                _envfile_index="$_envfile_end"
            else
                _envfile_result+='\['
            fi
        else
            _envfile_result+="${(b)_envfile_char}"
        fi
        _envfile_index=$(( _envfile_index + 1 ))
    done
    REPLY="$_envfile_result"
}

# Set REPLY to the expansion that starts with the $ at _envfile_pos, and advance _envfile_pos past it
# A $ that does not start a supported expansion stays as written.
_envfile_dollar() {
    local _envfile_mode="$1" _envfile_start="$_envfile_pos" _envfile_name _envfile_operator _envfile_value
    local _envfile_argument _envfile_length=0 _envfile_is_set _envfile_pattern=0
    local MATCH MBEGIN MEND
    if [[ "${_envfile_src[_envfile_start + 1]}" == "{" ]]; then
        _envfile_pos=$(( _envfile_start + 2 ))
        if [[ "${_envfile_src[_envfile_pos]}" == "#" ]]; then
            _envfile_length=1
            _envfile_pos=$(( _envfile_pos + 1 ))
        fi
        if ! [[ "${_envfile_src[_envfile_pos,-1]}" =~ '^[A-Za-z_][A-Za-z0-9_]*' ]]; then
            _envfile_literal_dollar "$_envfile_start"
            return 0
        fi
        _envfile_name="$MATCH"
        _envfile_pos=$(( _envfile_pos + ${#_envfile_name} ))
        case "${_envfile_src[_envfile_pos,-1]}" in
            (\}*) _envfile_operator="" ;;
            (:[-+=?]*) _envfile_operator="${_envfile_src[_envfile_pos,_envfile_pos + 1]}" ;;
            ('##'*|'%%'*) _envfile_operator="${_envfile_src[_envfile_pos,_envfile_pos + 1]}" ;;
            ([-+=?#%]*) _envfile_operator="${_envfile_src[_envfile_pos]}" ;;
            (*)
                _envfile_literal_dollar "$_envfile_start"
                return 0
                ;;
        esac
        if (( _envfile_length )) && [[ -n "$_envfile_operator" ]]; then
            _envfile_literal_dollar "$_envfile_start"
            return 0
        fi
        if (( _envfile_no_expand )); then
            _envfile_failure="expansions are not allowed"
            return 1
        fi
        if [[ "$_envfile_operator" == (=|:=|\?|:\?) ]]; then
            _envfile_failure="\${$_envfile_name$_envfile_operator...} is not supported"
            return 1
        fi
        _envfile_pos=$(( _envfile_pos + ${#_envfile_operator} ))
        if [[ -n "$_envfile_operator" ]]; then
            [[ "$_envfile_operator" != [#%]* ]] || _envfile_pattern=1
            _envfile_word "$_envfile_mode" 1 "$_envfile_pattern" || return 1
            _envfile_argument="$REPLY"
        fi
        _envfile_pos=$(( _envfile_pos + 1 ))
        _envfile_is_set=1
        _envfile_get "$_envfile_name" || _envfile_is_set=0
        _envfile_value="$REPLY"
        if (( _envfile_length )); then
            REPLY="${#_envfile_value}"
            return 0
        fi
        _envfile_apply "$_envfile_operator" "$_envfile_value" "$_envfile_is_set" "$_envfile_argument"
        return
    fi
    if ! [[ "${_envfile_src[_envfile_start + 1,-1]}" =~ '^[A-Za-z_][A-Za-z0-9_]*' ]]; then
        _envfile_literal_dollar "$_envfile_start"
        return 0
    fi
    _envfile_name="$MATCH"
    if (( _envfile_no_expand )); then
        _envfile_failure="expansions are not allowed"
        return 1
    fi
    _envfile_pos=$(( _envfile_start + 1 + ${#_envfile_name} ))
    _envfile_get "$_envfile_name"
    return 0
}

_envfile_literal_dollar() {
    _envfile_pos=$(( $1 + 1 ))
    REPLY='$'
}

# Set REPLY to the result of a ${name<operator>word} expansion
# Usage: _envfile_apply <operator> <value> <is set> <word>
_envfile_apply() {
    local _envfile_operator="$1" _envfile_value="$2" _envfile_is_set="$3" _envfile_argument="$4"
    case "$_envfile_operator" in
        ("") REPLY="$_envfile_value" ;;
        (:-) [[ -n "$_envfile_value" ]] && REPLY="$_envfile_value" || REPLY="$_envfile_argument" ;;
        (-) (( _envfile_is_set )) && REPLY="$_envfile_value" || REPLY="$_envfile_argument" ;;
        (:+) [[ -n "$_envfile_value" ]] && REPLY="$_envfile_argument" || REPLY="" ;;
        (+) (( _envfile_is_set )) && REPLY="$_envfile_argument" || REPLY="" ;;
        (*)
            REPLY="$_envfile_value"
            {
                {
                    case "$_envfile_operator" in
                        ("#") REPLY="${_envfile_value#${~_envfile_argument}}" ;;
                        ("##") REPLY="${_envfile_value##${~_envfile_argument}}" ;;
                        (%) REPLY="${_envfile_value%${~_envfile_argument}}" ;;
                        (%%) REPLY="${_envfile_value%%${~_envfile_argument}}" ;;
                    esac
                } 2>/dev/null
            } always {
                (( TRY_BLOCK_ERROR = 0 ))
            }
            ;;
    esac
    return 0
}
