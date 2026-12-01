# shellcheck shell=bash
# State config and state commands

# Print the persisted subdirectories of ~/.local/state, one per line
# They are the top-level directories of the state config.
persisted_state_dirs() {
  [[ -d "$STATE_CONFIG_PATH" ]] || return 0
  local entry name
  for entry in "$STATE_CONFIG_PATH"/*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    name="${entry##*/}"
    [[ "$name" != *[\*\?\[]* ]] || die "state config: $name: top-level names must be literal"
    [[ -d "$entry" && ! -L "$entry" ]] || die "state config: $name: top-level entries must be directories"
    echo "$name"
  done
}

# Print the strategy name of a rule file: the name of the strategy that a symlink points to, or
# "custom" for another executable
rule_strategy_name() {
  local path="$1"
  local resolved
  resolved="$(realpath "$path")"
  if [[ -L "$path" && "${resolved%/*}" == "$(realpath "$STRATEGIES_PATH")" ]]; then
    echo "${resolved##*/}"
  else
    echo custom
  fi
}

# Log a warning if the state config does not persist the directory of the sshd host key
warn_unpersisted_host_key() {
  local dirs
  dirs="$(persisted_state_dirs)"
  grep -qxF "$SSHD_STATE_DIR_NAME" <<<"$dirs" && return 0
  warn "the SSH host key is not persisted, so it changes on each restart"
}

# Write the rules of the state config to a file, as records of "<pattern> US <strategy> US <executable>"
# Exit with an error if the state config is not valid.
write_state_rules() {
  local output="$1"
  : >"$output"
  local dir
  for dir in $(persisted_state_dirs); do
    local count=0 path pattern
    while IFS= read -r -d '' path; do
      pattern="${path#"$STATE_CONFIG_PATH"/}"
      [[ "$pattern" != *$RS* && "$pattern" != *$US* ]] || die "state config: invalid rule name: $pattern"
      [[ -f "$path" && -x "$path" ]] || die "state config: $pattern: rule files must be executable strategies"
      printf '%s%s%s%s%s%s' "$pattern" "$US" "$(rule_strategy_name "$path")" "$US" "$path" "$RS" >>"$output"
      count=$((count + 1))
    done < <(find "$STATE_CONFIG_PATH/$dir" \( -type f -o -type l \) -print0 | LC_ALL=C sort -z)
    [[ "$count" -gt 0 ]] || die "state config: $dir: a persisted directory needs at least one rule file"
  done
}

# Match paths against state rules
# Reads paths as RS-terminated records on stdin, and prints "<path> US <result> RS" records, where
# <result> is the index of the winning rule (from 1), "none", or "ambiguous:<pattern>,<pattern>".
# Each path component of a rule is a glob: "*" and "?" match within one component, "[...]" matches
# one character, and a "**" component matches any number of components. The rule with more
# components wins. With equal components, a literal last component beats a glob, which beats "**".
match_state_rules() {
  local rules_file="$1"
  LC_ALL=C awk -v RS="$RS" -v FS="$US" -v rules_file="$rules_file" '
    function glob_to_regex(glob,    regex, index_, char, end_) {
      regex = ""
      for (index_ = 1; index_ <= length(glob); index_++) {
        char = substr(glob, index_, 1)
        if (char == "*") {
          regex = regex "[^/]*"
        } else if (char == "?") {
          regex = regex "[^/]"
        } else if (char == "[") {
          end_ = index(substr(glob, index_ + 1), "]")
          if (end_ <= 1) {
            regex = regex "\\["
          } else {
            bracket = substr(glob, index_ + 1, end_ - 1)
            if (substr(bracket, 1, 1) == "!") bracket = "^" substr(bracket, 2)
            regex = regex "[" bracket "]"
            index_ += end_
          }
        } else if (index("\\.+(){}|^$", char) > 0) {
          regex = regex "\\" char
        } else {
          regex = regex char
        }
      }
      return regex
    }
    BEGIN {
      while ((getline record < rules_file) > 0) {
        rule_count++
        split(record, fields, FS)
        pattern[rule_count] = fields[1]
        count = split(fields[1], components, "/")
        regex = "^"
        for (component = 1; component <= count; component++) {
          last = (component == count)
          if (components[component] == "**") {
            regex = regex (last ? ".*" : "([^/]+/)*")
          } else {
            regex = regex glob_to_regex(components[component]) (last ? "" : "/")
          }
        }
        rule_regex[rule_count] = regex "$"
        if (components[count] == "**") class = 0
        else if (components[count] ~ /[*?[]/) class = 1
        else class = 2
        rank[rule_count] = count * 3 + class
      }
    }
    {
      best = 0
      tied = ""
      for (rule = 1; rule <= rule_count; rule++) {
        if ($0 !~ rule_regex[rule]) continue
        if (best == 0 || rank[rule] > rank[best]) {
          best = rule
          tied = ""
        } else if (rank[rule] == rank[best]) {
          tied = tied "," pattern[rule]
        }
      }
      if (best == 0) result = "none"
      else if (tied != "") result = "ambiguous:" pattern[best] tied
      else result = best
      printf "%s%s%s%s", $0, FS, result, RS
    }
  '
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

# Print a side with its namespace, for comparisons
normalized_side() {
  if [[ "$1" == */* ]]; then
    echo "$1"
  else
    echo "$1/$default_namespace"
  fi
}

# Exit with an error unless both sides are given and differ
require_sides() {
  local first_option="$1"
  local first="$2"
  local second_option="$3"
  local second="$4"
  [[ -n "$first" && -n "$second" ]] || die "$command_key requires $first_option <side> and $second_option <side>"
  [[ "$(normalized_side "$first")" != "$(normalized_side "$second")" ]] || die "$first_option and $second_option name the same side"
}

# Plan a state sync between two endpoints, print the plan, and exit with an error if it refuses
# Usage: plan_state_sync <mode> <left-endpoint> <right-endpoint> <operation>
# <mode> is diff, merge or handoff. <operation> names the command in the error, e.g. "state merge".
plan_state_sync() {
  local mode="$1"
  local left="$2"
  local right="$3"
  local operation="$4"
  engine_run "$mode" "$left" "$right" state
  engine_print_plan
  engine_print_total "$engine_dir"
  [[ "$engine_refused" == false ]] || die "the $operation refuses"
}

# Select a side and open an endpoint for its state volume
open_side_state_endpoint() {
  select_side "$1"
  open_state_endpoint "$2"
}

# Usage: cmd_namespace_state_merge diff|merge
cmd_namespace_state_merge() {
  local mode="$1"
  require_sides --left "$opt_left" --right "$opt_right"
  local left right
  open_side_state_endpoint "$opt_left" left
  open_side_state_endpoint "$opt_right" right
  plan_state_sync merge "$left" "$right" "state merge"
  [[ "$mode" == merge ]] || return 0
  engine_apply "$left" "$right"
  log "Merged the state of $opt_left and $opt_right"
}

cmd_namespace_state_handoff() {
  require_sides --from "$opt_from" --to "$opt_to"
  local source target
  open_side_state_endpoint "$opt_from" source
  open_side_state_endpoint "$opt_to" target
  plan_state_sync handoff "$source" "$target" "state handoff"
  [[ "$opt_dry_run" == false ]] || return 0
  engine_apply "$source" "$target"
  log "Copied the state of $opt_from to $opt_to"
}
