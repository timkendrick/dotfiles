# shellcheck shell=bash
# Merge engine: compare the files of two endpoints, apply the rules and strategies, print the plan,
# and write the results to both endpoints
#
# Steps:
#   1. Scan both endpoints, and keep the paths whose content differs.
#   2. Find the rule of each differing path.
#   3. Read the files that a strategy needs from both endpoints into a private temporary directory.
#   4. Run the strategies, and derive the writes and deletions on each side.
#   5. Print the plan. For a merge or a handoff, apply it.

# Directory of the engine files of the current run
engine_dir=""
# Set to true when the plan has a refusal
engine_refused=false
# Kind of entity of the current run: project, project-state or state
engine_kind=""
# Set to true to scan the left endpoint of a project without checkouts: all its files are candidates.
# A project backup holds only untracked files, so its restore uses this.
engine_left_plain=false

engine_init() {
  ensure_work_dir
  engine_dir="$work_dir/engine-$RANDOM$RANDOM"
  mkdir -p "$engine_dir"/{left,right,inputs,out,stage-left,stage-right}
  : >"$engine_dir/worktrees"
  : >"$engine_dir/changed-left"
  : >"$engine_dir/changed-right"
  engine_refused=false
}

# Sort RS-terminated records
sort_records() {
  tr "$RS" '\0' | LC_ALL=C sort -z | tr '\0' "$RS"
}

# Print a byte count for people
human_size() {
  awk -v bytes="$1" 'BEGIN {
    split("B KB MB GB TB", units, " ")
    unit = 1
    while (bytes >= 1024 && unit < 5) { bytes /= 1024; unit++ }
    printf (unit == 1 ? "%d %s" : "%.1f %s"), bytes, units[unit]
  }'
}

# Join the path scans of two sides: write the worktree records ("<checkout> US <worktree> RS") to the
# worktrees file, and print the paths of both sides as "<path> RS" records
engine_join_names() {
  local left_scan="$1"
  local right_scan="$2"
  LC_ALL=C awk -v RS="$RS" -v FS="$US" -v worktrees="$engine_dir/worktrees" '
    $1 == "W" {
      key = $2 FS $3
      if (!(key in seen_worktree)) {
        seen_worktree[key] = 1
        printf "%s%s", key, RS >worktrees
      }
      next
    }
    $1 == "P" && !($2 in seen_path) {
      seen_path[$2] = 1
      printf "%s%s", $2, RS
    }
  ' "$left_scan" "$right_scan" | sort_records
}

# Join the file records of two sides, and print one record for each path whose content differs:
# "<path> US <left type> US <left mode> US <left size> US <left hash> US <right type> US ... RS"
# A missing side has "-" in all four fields.
engine_join_records() {
  local left_records="$1"
  local right_records="$2"
  LC_ALL=C awk -v RS="$RS" -v FS="$US" -v left="$left_records" '
    {
      side = (FILENAME == left) ? "l" : "r"
      if ($1 != "F") next
      data[side, $6] = $2 FS $3 FS $4 FS $5
      type[side, $6] = $2
      hash[side, $6] = $5
      paths[$6] = 1
    }
    END {
      missing = "-" FS "-" FS "-" FS "-"
      for (path in paths) {
        if ((("l", path) in data) && (("r", path) in data) && type["l", path] == type["r", path] && hash["l", path] == hash["r", path]) continue
        printf "%s%s%s%s%s%s", path, FS, ((("l", path) in data) ? data["l", path] : missing), FS, ((("r", path) in data) ? data["r", path] : missing), RS
      }
    }
  ' "$left_records" "$right_records" | sort_records
}

# Print the paths of difference records
record_paths() {
  awk -v RS="$RS" -v FS="$US" '{ printf "%s%s", $1, RS }' "$1"
}

# Print "<path> US <strategy> US <executable> US <boundary> RS" for each differing path, with the
# state config rules. The boundary is the persisted directory.
engine_resolve_state_rules() {
  local differences="$1"
  local rules="$engine_dir/state-rules"
  write_state_rules "$rules"
  record_paths "$differences" | match_state_rules "$rules" \
    | LC_ALL=C awk -v RS="$RS" -v FS="$US" -v rules="$rules" '
      BEGIN {
        while ((getline record < rules) > 0) {
          count++
          split(record, fields, FS)
          strategy[count] = fields[2]
          executable[count] = fields[3]
          pattern[count] = fields[1]
        }
      }
      {
        boundary = $1
        sub(/\/.*/, "", boundary)
        if ($2 == "none" || $2 ~ /^ambiguous:/) printf "%s%s%s%s%s%s%s%s", $1, FS, $2, FS, "", FS, boundary, RS
        else printf "%s%s%s%s%s%s%s%s", $1, FS, strategy[$2], FS, executable[$2], FS, boundary, RS
      }
    '
}

# Return 0 if a files rule pattern applies inside a worktree: the leading components of the pattern
# glob-match the components of the worktree path, one by one, before any "**" component
# A pattern without a slash (except at the end) matches at any depth, so it does not apply inside a
# worktree.
# Usage: pattern_reaches_worktree <pattern> <worktree>
pattern_reaches_worktree() {
  local pattern="$1"
  local worktree="$2"
  local trimmed="${pattern%/}"
  [[ "$trimmed" == /* || "$trimmed" == */* ]] || return 1
  trimmed="${trimmed#/}"
  local pattern_components=() worktree_components=()
  IFS=/ read -r -a pattern_components <<<"$trimmed"
  IFS=/ read -r -a worktree_components <<<"$worktree"
  [[ ${#pattern_components[@]} -ge ${#worktree_components[@]} ]] || return 1
  local index glob
  for ((index = 0; index < ${#worktree_components[@]}; index++)); do
    glob="${pattern_components[$index]}"
    [[ "$glob" != "**" ]] || return 1
    # shellcheck disable=SC2053
    [[ "${worktree_components[$index]}" == $glob ]] || return 1
  done
}

# Print "<path> US <strategy> US <executable> US <boundary> RS" for each differing path, with the
# files rules of a project. The boundary is the worktree that holds the path, or empty.
# A rule matches inside a worktree only if pattern_reaches_worktree accepts it.
engine_resolve_project_rules() {
  local differences="$1"
  local files_text="$2"
  local patterns=() strategies=() line pattern strategy
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*(#|$) ]]; then
      patterns+=("")
      strategies+=("")
    else
      read -r pattern strategy _ <<<"$line"
      patterns+=("$pattern")
      strategies+=("$strategy")
    fi
  done <<<"$files_text"

  # Group the paths by boundary: the deepest worktree that holds the path. Group <n> has the
  # boundary in <n>.boundary and the paths in <n>.paths. Group 0 holds the paths outside worktrees.
  local groups="$engine_dir/groups"
  rm -rf "$groups"
  mkdir -p "$groups"
  record_paths "$differences" | LC_ALL=C awk -v RS="$RS" -v FS="$US" -v worktrees="$engine_dir/worktrees" -v groups="$groups" '
    BEGIN {
      while ((getline record < worktrees) > 0) {
        split(record, fields, FS)
        count++
        worktree[count] = fields[2]
      }
    }
    {
      best = 0
      for (i = 1; i <= count; i++) {
        # The worktree "." (a checkout at the project root) contains every path
        if ((worktree[i] == "." || index($0, worktree[i] "/") == 1) && (best == 0 || length(worktree[i]) > length(worktree[best]))) {
          best = i
        }
      }
      if (!(best in started)) {
        started[best] = 1
        printf "%s%s", (best == 0 ? "" : worktree[best]), RS >(groups "/" best ".boundary")
      }
      printf "%s%s", $0, RS >(groups "/" best ".paths")
    }
  '

  local index strategies_file="$engine_dir/rule-strategies"
  for ((index = 0; index < ${#strategies[@]}; index++)); do
    printf '%s%s' "${strategies[$index]}" "$RS"
  done >"$strategies_file"
  local paths_file boundary eligible exclude_file="$engine_dir/rule-patterns"
  for paths_file in "$groups"/*.paths; do
    [[ -e "$paths_file" ]] || continue
    IFS= read -r -d "$RS" boundary <"${paths_file%.paths}.boundary" || true
    : >"$exclude_file"
    for ((index = 0; index < ${#patterns[@]}; index++)); do
      pattern="${patterns[$index]}"
      eligible=true
      if [[ -n "$pattern" && -n "$boundary" && "$boundary" != . ]]; then
        pattern_reaches_worktree "$pattern" "$boundary" || eligible=false
      fi
      if [[ "$eligible" == true ]]; then
        printf '%s\n' "$pattern" >>"$exclude_file"
      else
        echo >>"$exclude_file"
      fi
    done
    engine_match_ignore_rules "$exclude_file" "$strategies_file" "$paths_file" "$boundary" ""
  done
}

# Match paths against gitignore rules, and print "<path> US <strategy> US <executable> US <boundary> RS"
# for each path. The last matching rule wins. Line <n> of the patterns file is the pattern of the rule
# with record <n> in the strategies file. An empty line is a rule that matches nothing.
# The rules match the paths without the prefix.
# Usage: engine_match_ignore_rules <patterns-file> <strategies-file> <paths-file> <boundary> <prefix>
engine_match_ignore_rules() {
  local patterns_file="$1"
  local strategies_file="$2"
  local paths_file="$3"
  local boundary="$4"
  local prefix="$5"
  local repo="$engine_dir/rules-repo"
  if [[ ! -d "$repo" ]]; then
    git init --quiet "$repo"
    git -C "$repo" config core.ignorecase false
  fi
  cp "$patterns_file" "$repo/.git/info/exclude"
  local status=0
  LC_ALL=C awk -v RS="$RS" -v prefix="$prefix" '{ printf "%s%s", substr($0, length(prefix) + 1), RS }' "$paths_file" \
    | tr "$RS" '\0' \
    | git -C "$repo" -c core.excludesFile=/dev/null check-ignore --no-index --verbose -z --non-matching --stdin \
    >"$engine_dir/check-ignore" || status=$?
  [[ "$status" -le 1 ]] || die "cannot match the file rules"
  # Each result has the fields <source> <line number> <pattern> <path>. The line number is empty
  # if no rule matches.
  tr '\0' "$RS" <"$engine_dir/check-ignore" | LC_ALL=C awk -v RS="$RS" -v FS="$US" -v OFS="$US" \
    -v strategies="$strategies_file" -v boundary="$boundary" -v prefix="$prefix" -v strategies_path="$STRATEGIES_PATH" '
    BEGIN {
      while ((getline strategy < strategies) > 0) strategy_of[++count] = strategy
    }
    {
      field = (NR - 1) % 4
      if (field == 1) line_number = $0
      if (field != 3) next
      if (line_number == "") printf "%s%s%s%s%s%s%s%s", prefix $0, OFS, "none", OFS, "", OFS, boundary, RS
      else printf "%s%s%s%s%s%s%s%s", prefix $0, OFS, strategy_of[line_number], OFS, strategies_path "/" strategy_of[line_number], OFS, boundary, RS
    }
  '
}

# Print "<path> US <strategy> US <executable> US <boundary> RS" for each differing path, with the
# rules of the project state entries, given as the JSON list of the "state" key. The boundary is
# the state directory: the first component of the path. The rules of an entry match the paths
# relative to its directory.
engine_resolve_project_state_rules() {
  local differences="$1"
  local state="$2"
  local names name
  names="$(jq --raw-output '.[].name' <<<"$state")"
  local paths_file="$engine_dir/state-paths" patterns_file="$engine_dir/rule-patterns" strategies_file="$engine_dir/rule-strategies"
  for name in $names; do
    record_paths "$differences" | LC_ALL=C awk -v RS="$RS" -v prefix="$name/" \
      'index($0, prefix) == 1 { printf "%s%s", $0, RS }' >"$paths_file"
    [[ -s "$paths_file" ]] || continue
    jq --raw-output --arg name "$name" '.[] | select(.name == $name) | (.files // [])[] | .pattern' <<<"$state" >"$patterns_file"
    jq --raw-output --arg name "$name" --arg rs "$RS" '.[] | select(.name == $name) | (.files // [])[] | .strategy + $rs' \
      <<<"$state" | tr -d '\n' >"$strategies_file"
    engine_match_ignore_rules "$patterns_file" "$strategies_file" "$paths_file" "$name" "$name/"
  done
}

# Join the resolved rules with the differences:
# "<path> US <strategy> US <executable> US <boundary> US <left 4 fields> US <right 4 fields> RS"
engine_join_rules() {
  local resolved="$1"
  local differences="$2"
  LC_ALL=C awk -v RS="$RS" -v FS="$US" -v resolved="$resolved" '
    BEGIN {
      while ((getline record < resolved) > 0) {
        split(record, fields, FS)
        rule[fields[1]] = fields[2] FS fields[3] FS fields[4]
      }
    }
    {
      rest = substr($0, length($1) + 2)
      printf "%s%s%s%s%s%s", $1, FS, rule[$1], FS, rest, RS
    }
  ' "$differences"
}

# Read files from an endpoint into a local directory
# Usage: engine_fetch <endpoint> <paths-file> <directory>
engine_fetch() {
  local endpoint="$1"
  local paths="$2"
  local directory="$3"
  [[ -s "$paths" ]] || return 0
  endpoint_exec --stdin "$endpoint" read "$(endpoint_root "$endpoint")" <"$paths" \
    | tar --extract --file - --directory "$directory" \
    || die "cannot read the files of $(endpoint_label "$endpoint")"
}

# Print the input file of a strategy for one side: the fetched file, a file with the target of a
# fetched symlink, or nothing if the side has no file
engine_input() {
  local side="$1"
  local path="$2"
  local type="$3"
  case "$type" in
    -) return ;;
    l)
      local input="$engine_dir/inputs/$side/$path"
      mkdir -p "$(dirname "$input")"
      printf '%s' "$(readlink "$engine_dir/$side/$path")" >"$input"
      echo "$input"
      ;;
    *) echo "$engine_dir/$side/$path" ;;
  esac
}

file_hash() {
  sha256sum <"$1" | cut -c1-64
}

# Write a result file into a stage directory
# Usage: engine_stage <stage> <path> <type> <mode> <result-file>
engine_stage() {
  local target="$1/$2"
  mkdir -p "$(dirname "$target")"
  if [[ "$3" == l ]]; then
    ln -s "$(cat "$5")" "$target"
  else
    cp "$5" "$target"
    chmod "$4" "$target"
  fi
}

# Run the strategies and plan the changes
# Usage: engine_plan <mode> <left-endpoint> <right-endpoint> <ruled-records>
# Writes "<path> US <strategy> US <outcome> US <left-op> US <right-op> US <size> RS" records to
# $engine_dir/actions, the unmatched records to $engine_dir/unmatched, and the refusals to
# $engine_dir/refusals. The operations are "none", "write" or "delete".
engine_plan() {
  local mode="$1"
  local left_endpoint="$2"
  local right_endpoint="$3"
  local ruled="$4"
  : >"$engine_dir/actions"
  : >"$engine_dir/unmatched"
  : >"$engine_dir/refusals"
  : >"$engine_dir/fetch-left"
  : >"$engine_dir/fetch-right"
  : >"$engine_dir/runnable"

  local path strategy executable boundary ltype lmode lsize lhash rtype rmode rsize rhash
  while IFS="$US" read -r -d "$RS" path strategy executable boundary ltype lmode lsize lhash rtype rmode rsize rhash; do
    case "$strategy" in
      none)
        printf '%s%s%s%s%s%s%s%s' "$path" "$US" "$boundary" "$US" "$ltype" "$US" "$rtype" "$RS" >>"$engine_dir/unmatched"
        continue
        ;;
      ambiguous:*)
        printf '%s%s%s%s' "$path" "$US" "several rules of equal rank match: ${strategy#ambiguous:}" "$RS" >>"$engine_dir/refusals"
        continue
        ;;
      exclude) continue ;;
    esac
    if [[ "$mode" == handoff ]]; then
      strategy=left
      executable="$STRATEGIES_PATH/left"
    fi
    [[ "$ltype" == - ]] || printf '%s%s' "$path" "$RS" >>"$engine_dir/fetch-left"
    [[ "$rtype" == - ]] || printf '%s%s' "$path" "$RS" >>"$engine_dir/fetch-right"
    printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s' \
      "$path" "$US" "$strategy" "$US" "$executable" "$US" "$boundary" "$US" \
      "$ltype" "$US" "$lmode" "$US" "$lhash" "$US" "$rtype" "$US" "$rmode" "$US" "$rhash" "$US" "$lsize" "$US" "$rsize" "$RS" \
      >>"$engine_dir/runnable"
  done <"$ruled"

  engine_fetch "$left_endpoint" "$engine_dir/fetch-left" "$engine_dir/left"
  engine_fetch "$right_endpoint" "$engine_dir/fetch-right" "$engine_dir/right"

  local left_input right_input output status result_type result_mode result_hash left_op right_op outcome size
  while IFS="$US" read -r -d "$RS" path strategy executable boundary ltype lmode lhash rtype rmode rhash lsize rsize; do
    left_input="$(engine_input left "$path" "$ltype")"
    right_input="$(engine_input right "$path" "$rtype")"
    output="$engine_dir/out/$path"
    mkdir -p "$(dirname "$output")"
    status=0
    "$executable" "$left_input" "$right_input" >"$output" 2>"$engine_dir/strategy-error" || status=$?
    left_op=none
    right_op=none
    size=0
    case "$status" in
      0)
        if [[ -n "$left_input" ]] && cmp -s "$output" "$left_input"; then
          result_type="$ltype"
          result_mode="$lmode"
        elif [[ -n "$right_input" ]] && cmp -s "$output" "$right_input"; then
          result_type="$rtype"
          result_mode="$rmode"
        else
          result_type=f
          result_mode="${lmode/-/$rmode}"
        fi
        if [[ "$result_type" == l ]]; then
          result_hash="$(printf '%s' "$(cat "$output")" | sha256sum | cut -c1-64)"
        else
          result_hash="$(file_hash "$output")"
        fi
        size="$(wc -c <"$output" | tr -d ' ')"
        if [[ "$ltype" != "$result_type" || "$lhash" != "$result_hash" ]]; then
          left_op=write
          engine_stage "$engine_dir/stage-left" "$path" "$result_type" "$result_mode" "$output"
        fi
        if [[ "$rtype" != "$result_type" || "$rhash" != "$result_hash" ]]; then
          right_op=write
          engine_stage "$engine_dir/stage-right" "$path" "$result_type" "$result_mode" "$output"
        fi
        outcome=merged
        ;;
      2) outcome=skipped ;;
      3)
        [[ "$ltype" == - ]] || left_op=delete
        [[ "$rtype" == - ]] || right_op=delete
        outcome=deleted
        ;;
      *)
        printf '%s%s%s%s' "$path" "$US" "conflict ($strategy, exit status $status): $(head -c 200 "$engine_dir/strategy-error" | tr '\n' ' ')" "$RS" \
          >>"$engine_dir/refusals"
        continue
        ;;
    esac
    printf '%s%s%s%s%s%s%s%s%s%s%s%s' "$path" "$US" "$strategy" "$US" "$outcome" "$US" "$left_op" "$US" "$right_op" "$US" "$size" "$RS" \
      >>"$engine_dir/actions"
    if [[ "$engine_kind" == project ]]; then
      engine_record_change left "$left_op" "$path" "$boundary"
      engine_record_change right "$right_op" "$path" "$boundary"
    fi
  done <"$engine_dir/runnable"
  [[ ! -s "$engine_dir/refusals" ]] || engine_refused=true
}

# Record the worktree of a changed path, for the sync hooks
engine_record_change() {
  local side="$1"
  local op="$2"
  local path="$3"
  local boundary="$4"
  [[ "$op" != none ]] || return 0
  local checkout worktree
  while IFS="$US" read -r -d "$RS" checkout worktree; do
    if [[ "$worktree" == "$boundary" ]]; then
      if ! tr "$RS" '\n' <"$engine_dir/changed-$side" | grep -qxF "$checkout$US$worktree"; then
        printf '%s%s%s%s' "$checkout" "$US" "$worktree" "$RS" >>"$engine_dir/changed-$side"
      fi
      return 0
    fi
  done <"$engine_dir/worktrees"
  # A change outside the worktrees still runs the project hook
  if [[ ! -s "$engine_dir/changed-$side" ]]; then
    printf '%s' "$RS" >"$engine_dir/changed-$side"
  fi
}

# Print the description of an action
action_description() {
  local outcome="$1"
  local left_op="$2"
  local right_op="$3"
  case "$outcome" in
    skipped) echo "skip" ;;
    deleted)
      if [[ "$left_op" == delete && "$right_op" == delete ]]; then
        echo "delete on both sides"
      elif [[ "$left_op" == delete ]]; then
        echo "delete on left"
      else
        echo "delete on right"
      fi
      ;;
    merged)
      if [[ "$left_op" == write && "$right_op" == write ]]; then
        echo "merge"
      elif [[ "$right_op" == write ]]; then
        echo "write to right"
      elif [[ "$left_op" == write ]]; then
        echo "write to left"
      else
        echo "no change"
      fi
      ;;
  esac
}

# Print the plan of the file changes: the items of the report section that engine_run starts, and
# the sections of the unmatched and the refused files
engine_print_plan() {
  local path strategy outcome left_op right_op size rows=""
  while IFS="$US" read -r -d "$RS" path strategy outcome left_op right_op size; do
    rows+="$(printf '%-44s %-20s %s' "$path" "$strategy" "$(action_description "$outcome" "$left_op" "$right_op")")"$'\n'
  done <"$engine_dir/actions"
  section_items "${rows%$'\n'}"
  print_section "$(unmatched_title "$engine_kind")" "$(engine_print_unmatched)"
  if [[ -s "$engine_dir/refusals" ]]; then
    local reason
    print_section Refused "$(while IFS="$US" read -r -d "$RS" path reason; do
      printf '%-44s %s\n' "$path" "$reason"
    done <"$engine_dir/refusals")"
  fi
}

# Print the "Total" report section: the number and the size of the files that the plans of engine
# runs write or delete
# Usage: engine_print_total <engine-dir>...
engine_print_total() {
  local dir path strategy outcome left_op right_op size count=0 total=0
  for dir in "$@"; do
    while IFS="$US" read -r -d "$RS" path strategy outcome left_op right_op size; do
      if [[ "$left_op" != none || "$right_op" != none ]]; then
        count=$((count + 1))
        total=$((total + size))
      fi
    done <"$dir/actions"
  done
  local noun="files"
  [[ "$count" -ne 1 ]] || noun="file"
  print_section Total "$count $noun to sync, $(human_size "$total")"
}

# Print the title of the report section that engine_run starts
# Usage: engine_section_title project|project-state|state
engine_section_title() {
  case "$1" in
    project|state) echo Files ;;
    project-state) echo State ;;
  esac
}

# Print the title of the report section of the files that match no rule
# Usage: unmatched_title project|project-state|state
unmatched_title() {
  case "$1" in
    project) echo "Untracked files (no project sync rules)" ;;
    project-state) echo "Unmatched state files (no project state rules)" ;;
    state) echo "Unmatched files (no state rules)" ;;
  esac
}

# Print the unmatched paths, grouped by the first directory below their boundary
# Usage: engine_print_unmatched [single-side]
engine_print_unmatched() {
  LC_ALL=C awk -v RS="$RS" -v FS="$US" -v single_side="${1:-}" '
    {
      path = $1
      boundary = ($2 == ".") ? "" : $2
      rest = (boundary == "" || boundary == path) ? path : substr(path, length(boundary) + 2)
      if (index(rest, "/") > 0) {
        key = (boundary == "" || boundary == path ? "" : boundary "/") substr(rest, 1, index(rest, "/"))
      } else {
        key = path
      }
      if (!(key in count)) order[++keys] = key
      count[key]++
      first[key] = path
      if (single_side != "") note[key] = "untracked"
      else if ($3 == "-") note[key] = "right only"
      else if ($4 == "-") note[key] = "left only"
      else note[key] = "differs"
    }
    END {
      for (i = 1; i <= keys; i++) {
        key = order[i]
        if (count[key] > 1) printf "%-44s %d files differ\n", key, count[key]
        else printf "%-44s %s\n", first[key], note[key]
      }
    }
  ' "$engine_dir/unmatched"
}

# Write the planned changes to an endpoint
engine_apply_side() {
  local side="$1"
  local endpoint="$2"
  local root
  root="$(endpoint_root "$endpoint")"
  local writes="$engine_dir/writes-$side" deletes="$engine_dir/deletes-$side"
  local path strategy outcome left_op right_op size op
  : >"$writes"
  : >"$deletes"
  while IFS="$US" read -r -d "$RS" path strategy outcome left_op right_op size; do
    op="$left_op"
    [[ "$side" == left ]] || op="$right_op"
    case "$op" in
      write) printf '%s\0' "$path" >>"$writes" ;;
      delete) printf '%s%s' "$path" "$RS" >>"$deletes" ;;
    esac
  done <"$engine_dir/actions"
  if [[ -s "$writes" ]]; then
    log "Writing $(tr -cd '\0' <"$writes" | wc -c | tr -d ' ') files to $(endpoint_label "$endpoint")"
    (
      cd "$engine_dir/stage-$side"
      if tar --version 2>/dev/null | grep -q bsdtar; then
        COPYFILE_DISABLE=1 tar --create --file - --no-recursion --null --files-from "$writes" \
          --no-xattrs --no-acls --no-fflags --no-mac-metadata
      else
        tar --create --file - --no-recursion --null --files-from "$writes"
      fi
    ) | endpoint_exec --stdin "$endpoint" write "$root" || die "cannot write the files of $(endpoint_label "$endpoint")"
  fi
  if [[ -s "$deletes" ]]; then
    log "Deleting $(tr -cd "$RS" <"$deletes" | wc -c | tr -d ' ') files on $(endpoint_label "$endpoint")"
    endpoint_exec --stdin "$endpoint" delete "$root" <"$deletes" || die "cannot delete the files of $(endpoint_label "$endpoint")"
  fi
}

# Compare the files of two endpoints and plan the merge
# Prints the header of the "Files" report section, and the output of the scans below it. The items of
# the section follow in engine_print_plan.
# Usage: engine_run <mode> <left-endpoint> <right-endpoint> state
#        engine_run <mode> <left-endpoint> <right-endpoint> project <files-rules> <checkout> <vcs> ...
#        engine_run <mode> <left-endpoint> <right-endpoint> project-state <state-json>
# <mode> is diff, merge or handoff. In a handoff, every matched rule uses the "left" strategy,
# except "exclude" rules. The endpoints of project-state have the root ~/.local/state, and the
# state JSON is the list of the "state" key of the project config.
engine_run() {
  local mode="$1"
  local left_endpoint="$2"
  local right_endpoint="$3"
  local kind="$4"
  shift 4
  engine_init
  engine_kind="$kind"
  section_header "$(engine_section_title "$kind")"
  echo "Scanning $(endpoint_label "$left_endpoint") and $(endpoint_label "$right_endpoint")" | indent_tool_output >&2
  if [[ "$kind" == state ]]; then
    local dirs=()
    local dir
    for dir in $(persisted_state_dirs); do
      dirs+=("$dir")
    done
    write_state_rules "$engine_dir/state-rules"
    with_indented_stderr endpoint_exec "$left_endpoint" scan-state "$(endpoint_root "$left_endpoint")" ${dirs[@]+"${dirs[@]}"} >"$engine_dir/left.scan" \
      || die "cannot scan $(endpoint_label "$left_endpoint")"
    with_indented_stderr endpoint_exec "$right_endpoint" scan-state "$(endpoint_root "$right_endpoint")" ${dirs[@]+"${dirs[@]}"} >"$engine_dir/right.scan" \
      || die "cannot scan $(endpoint_label "$right_endpoint")"
    engine_join_names "$engine_dir/left.scan" "$engine_dir/right.scan" >"$engine_dir/paths"
    engine_resolve_state_rules "$engine_dir/paths" >"$engine_dir/resolved"
  elif [[ "$kind" == project-state ]]; then
    local state="$1" names=()
    local name
    for name in $(jq --raw-output '.[].name' <<<"$state"); do
      names+=("$name")
    done
    with_indented_stderr endpoint_exec "$left_endpoint" scan-state "$(endpoint_root "$left_endpoint")" ${names[@]+"${names[@]}"} >"$engine_dir/left.scan" \
      || die "cannot scan $(endpoint_label "$left_endpoint")"
    with_indented_stderr endpoint_exec "$right_endpoint" scan-state "$(endpoint_root "$right_endpoint")" ${names[@]+"${names[@]}"} >"$engine_dir/right.scan" \
      || die "cannot scan $(endpoint_label "$right_endpoint")"
    engine_join_names "$engine_dir/left.scan" "$engine_dir/right.scan" >"$engine_dir/paths"
    engine_resolve_project_state_rules "$engine_dir/paths" "$state" >"$engine_dir/resolved"
  else
    local files_rules="$1"
    shift
    local left_args=("$@")
    [[ "$engine_left_plain" == false ]] || left_args=()
    with_indented_stderr endpoint_exec "$left_endpoint" scan-project "$(endpoint_root "$left_endpoint")" ${left_args[@]+"${left_args[@]}"} >"$engine_dir/left.scan" \
      || die "cannot scan $(endpoint_label "$left_endpoint")"
    with_indented_stderr endpoint_exec "$right_endpoint" scan-project "$(endpoint_root "$right_endpoint")" "$@" >"$engine_dir/right.scan" \
      || die "cannot scan $(endpoint_label "$right_endpoint")"
    engine_join_names "$engine_dir/left.scan" "$engine_dir/right.scan" >"$engine_dir/paths"
    engine_resolve_project_rules "$engine_dir/paths" "$files_rules" >"$engine_dir/resolved"
  fi
  engine_read_records "$left_endpoint" >"$engine_dir/left.records"
  engine_read_records "$right_endpoint" >"$engine_dir/right.records"
  engine_join_records "$engine_dir/left.records" "$engine_dir/right.records" >"$engine_dir/differences"
  engine_join_rules "$engine_dir/resolved" "$engine_dir/differences" >"$engine_dir/ruled"
  engine_plan "$mode" "$left_endpoint" "$right_endpoint" "$engine_dir/ruled"
}

# Print the file records of an endpoint for the resolved paths that an exclude rule does not match
# dev does not read the content of the excluded files.
engine_read_records() {
  local endpoint="$1"
  LC_ALL=C awk -v RS="$RS" -v FS="$US" '$2 != "exclude" { printf "%s%s", $1, RS }' "$engine_dir/resolved" \
    >"$engine_dir/hashed-paths"
  [[ -s "$engine_dir/hashed-paths" ]] || return 0
  with_indented_stderr endpoint_exec --stdin "$endpoint" records "$(endpoint_root "$endpoint")" <"$engine_dir/hashed-paths" \
    || die "cannot read the files of $(endpoint_label "$endpoint")"
}

# Apply the plan of the last engine_run to both endpoints
engine_apply() {
  local left_endpoint="$1"
  local right_endpoint="$2"
  engine_apply_side left "$left_endpoint"
  engine_apply_side right "$right_endpoint"
}

# Run a strategy on two texts, and print the result
# Usage: run_text_strategy <strategy> <left-text> <right-text>
# Exits with the status of the strategy.
run_text_strategy() {
  local strategy="$1"
  ensure_work_dir
  printf '%s' "$2" >"$work_dir/text-left"
  printf '%s' "$3" >"$work_dir/text-right"
  "$STRATEGIES_PATH/$strategy" "$work_dir/text-left" "$work_dir/text-right"
}
