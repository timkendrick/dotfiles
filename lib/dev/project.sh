# shellcheck shell=bash
# Project config, validation, lifecycle and container access

PROJECT_NAME_PATTERN='^[a-z0-9]([-a-z0-9]{0,28}[a-z0-9])?$'
STORAGE_SIZE_PATTERN='^[0-9]+(\.[0-9]+)?(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$'
# Prefix of the error lines that "project edit" adds to the editor contents
EDIT_ERROR_PREFIX="# dev error: "
DEFAULT_PROJECT_DOCUMENT=$'project:\n  checkouts: []\nfiles: []'

validate_project_name() {
  [[ "$1" =~ $PROJECT_NAME_PATTERN ]] \
    || die "invalid project name: $1 (use at most 30 lowercase letters, digits and '-', starting and ending with a letter or digit)"
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

project_exists() {
  resource_exists configmap "$(project_resource "$1")"
}

require_project() {
  validate_project_name "$1"
  project_exists "$1" || die "project $1 does not exist in namespace $namespace of $(resolve_context)"
}

# Print the project document of a project: a YAML mapping with the keys "project" and "files"
project_document() {
  local configmap
  configmap="$(kube get configmap "$(project_resource "$1")" --output json)" || die "cannot read the config of project $1"
  jq --raw-output '.data."project.yaml" // ""' <<<"$configmap"
}

# Print a YAML document as JSON. An empty document is an empty object.
yaml_to_json() {
  local json
  json="$(yq --output-format=json '.' -)" || return 1
  if [[ -z "$json" || "$json" == null ]]; then
    echo '{}'
  else
    echo "$json"
  fi
}

# Print the project definition (the "project" key of the project document) of a project as JSON
project_definition() {
  local document
  document="$(project_document "$1")"
  document_definition "$document" || die "the project document of $1 is not valid YAML"
}

# Print the "project" key of a project document as JSON
document_definition() {
  document_project_yaml "$1" | yaml_to_json
}

# Print the "project" key of a project document as YAML
document_project_yaml() {
  yq '.project // {}' <<<"$1"
}

# Print the "state" key of a project document as JSON, or an empty list
document_state_json() {
  yq --output-format=json --indent=0 '.state // []' <<<"$1"
}

# Print the names of the project state directories of a project document as a JSON list
document_state_names() {
  yq --output-format=json --indent=0 '[(.state // [])[] | .name]' <<<"$1"
}

# Print the names of the project state directories of a project as a JSON list
project_state_names() {
  local document
  document="$(project_document "$1")"
  document_state_names "$document" || die "the project document of $1 is not valid YAML"
}

# Print the file rules of a project document as lines of "<pattern> <strategy>"
# The comments of the rules become "#" lines before a rule, a "# <comment>" after a rule, or "#"
# lines after the last rule.
document_files_lines() {
  yq --output-format=json '{
    "rules": ((.files // []) | map({
      "pattern": .pattern,
      "strategy": .strategy,
      "head": ([., (.. | key)] | map(head_comment)),
      "line": ([.., (.. | key)] | map(line_comment)),
      "foot": ([.., (.. | key)] | map(foot_comment))
    })),
    "trailing": (.files | key | foot_comment)
  }' <<<"$1" | jq --raw-output '
    def comment_lines: map(select(. != "") | split("\n")[]) | map("# " + .)[];
    (.rules[] | (
      (.head | comment_lines),
      ([.pattern, .strategy] | join(" "))
        + (.line | map(select(. != "")) | if length > 0 then "  # " + join("; ") else "" end),
      (.foot | comment_lines)
    )),
    ([.trailing] | comment_lines)
  '
}

# Print a list of file rules as YAML, from lines of "<pattern> <strategy>"
# This reverses document_files_lines: "#" lines before a rule become its head comment, and a
# "# <comment>" after a rule becomes its line comment.
files_lines_to_yaml() {
  local line pattern strategy comment yaml="" rules=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*$ ]]; then
      continue
    fi
    if [[ "$line" =~ ^[[:space:]]*(#.*)$ ]]; then
      yaml+="${BASH_REMATCH[1]}"$'\n'
      continue
    fi
    read -r pattern strategy comment <<<"$line"
    yaml+="- pattern: $(jq --null-input --arg value "$pattern" '$value')"$'\n'
    yaml+="  strategy: $(jq --null-input --arg value "$strategy" '$value') $comment"$'\n'
    rules=$((rules + 1))
  done <<<"$1"
  if [[ "$rules" -eq 0 ]]; then
    printf '%s[]\n' "$yaml"
  else
    yq '.. style=""' <<<"$yaml"
  fi
}

# Print the project state entries of a project document as lines of "<name> <pattern> <strategy>",
# and a line "<name>" for an entry without rules
# The comments of an entry become "#" lines before its first line or after its last line. The comments
# of a rule become "#" lines before the rule, or a "# <comment>" after the rule.
document_state_lines() {
  yq --output-format=json '{
    "entries": ((.state // []) | map({
      "name": .name,
      "head": ([., (.name | key), (.files | key)] | map(head_comment)),
      "line": ([.name, (.name | key), (.files | key)] | map(line_comment)),
      "foot": ([., .name, (.name | key)] | map(foot_comment)),
      "rules": ((.files // []) | map({
        "pattern": .pattern,
        "strategy": .strategy,
        "head": ([., (.. | key)] | map(head_comment)),
        "line": ([.., (.. | key)] | map(line_comment)),
        "foot": ([.., (.. | key)] | map(foot_comment))
      }))
    })),
    "trailing": (.state | key | foot_comment)
  }' <<<"$1" | jq --raw-output '
    def comment_lines: map(select(. != "") | split("\n")[]) | map("# " + .)[];
    def line_suffix: map(select(. != "")) | if length > 0 then "  # " + join("; ") else "" end;
    (.entries[] | . as $entry | (
      ($entry.head | comment_lines),
      ($entry.line | comment_lines),
      (if ($entry.rules | length) == 0 then $entry.name
       else ($entry.rules[] | (
         (.head | comment_lines),
         ([$entry.name, .pattern, .strategy] | join(" ")) + (.line | line_suffix),
         (.foot | comment_lines)
       )) end),
      ($entry.foot | comment_lines)
    )),
    ([.trailing] | comment_lines)
  '
}

# Print a list of project state entries as YAML, from lines of document_state_lines
# The entries keep the order of their first lines. "#" lines before the first line of an entry
# become its head comment, and "#" lines before a rule become the head comment of the rule.
state_lines_to_yaml() {
  local names=() heads=() rules=() feet=() pending="" trailing=""
  local line name pattern strategy comment index found
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*$ ]]; then
      continue
    fi
    if [[ "$line" =~ ^[[:space:]]*(#.*)$ ]]; then
      pending+="${BASH_REMATCH[1]}"$'\n'
      continue
    fi
    read -r name pattern strategy comment <<<"$line"
    if [[ "$pattern" == \#* ]]; then
      comment="$pattern"
      pattern=""
      strategy=""
    fi
    found=-1
    for ((index = 0; index < ${#names[@]}; index++)); do
      if [[ "${names[$index]}" == "$name" ]]; then
        found="$index"
        break
      fi
    done
    if [[ "$found" -lt 0 ]]; then
      found="${#names[@]}"
      names+=("$name")
      heads+=("$pending")
      rules+=("")
      feet+=("")
      pending=""
    fi
    if [[ -z "$pattern" ]]; then
      [[ -z "$comment" ]] || heads[found]+="$comment"$'\n'
      feet[found]+="$pending"
    else
      [[ -z "$pending" ]] || rules[found]+="$(printf '%s' "$pending" | sed 's/^/    /')"$'\n'
      rules[found]+="    - pattern: $(jq --null-input --arg value "$pattern" '$value')"$'\n'
      rules[found]+="      strategy: $(jq --null-input --arg value "$strategy" '$value') $comment"$'\n'
    fi
    pending=""
  done <<<"$1"
  trailing="$pending"
  if [[ ${#names[@]} -eq 0 ]]; then
    printf '%s[]\n' "$trailing"
    return
  fi
  local yaml=""
  for ((index = 0; index < ${#names[@]}; index++)); do
    yaml+="${heads[$index]}"
    yaml+="- name: $(jq --null-input --arg value "${names[$index]}" '$value')"$'\n'
    [[ -z "${rules[$index]}" ]] || yaml+="  files:"$'\n'"${rules[$index]}"
    yaml+="${feet[$index]}"
  done
  yaml+="$trailing"
  yq '.. style=""' <<<"$yaml"
}

# Print a project document with the "project", "files" and "state" keys from YAML texts
# The document has no "state" key if the state YAML is empty.
# Usage: assemble_document <project-yaml> <files-yaml> [<state-yaml>]
assemble_document() {
  local project_yaml="${1:-"{}"}"
  local files_yaml="${2:-"[]"}"
  local state_yaml="${3:-}"
  local indent=$'\n  '
  local text
  text="$(printf 'project:\n  %s\nfiles:\n  %s\n' "${project_yaml//$'\n'/$indent}" "${files_yaml//$'\n'/$indent}")"
  [[ -z "$state_yaml" ]] || text+="$(printf '\nstate:\n  %s\n' "${state_yaml//$'\n'/$indent}")"
  normalize_document "$text"
}

# Print the comments of a project document and of its keys as JSON
document_key_comments() {
  yq --output-format=json --indent=0 '{
    "document": head_comment,
    "project_head": (.project | key | head_comment),
    "project_line": (.project | key | line_comment),
    "files_head": (.files | key | head_comment),
    "files_line": (.files | key | line_comment),
    "state_head": (.state | key | head_comment),
    "state_line": (.state | key | line_comment)
  }' <<<"$1"
}

# Print a project document with the comments of document_key_comments
# Usage: apply_key_comments <document> <comments>
apply_key_comments() {
  # shellcheck disable=SC2016
  COMMENTS="$2" yq '
    (strenv(COMMENTS) | from_json) as $comments
    | . head_comment = $comments.document
    | (.project | key) head_comment = $comments.project_head
    | (.project | key) line_comment = $comments.project_line
    | (.files | key) head_comment = $comments.files_head
    | (.files | key) line_comment = $comments.files_line
    | with(select(has("state"));
        (.state | key) head_comment = $comments.state_head
        | (.state | key) line_comment = $comments.state_line)
  ' <<<"$1"
}

# Print a project document in the layout of yq. The comments remain.
normalize_document() {
  yq '.' <<<"$1"
}

# Write the project ConfigMap
write_project_config() {
  local name="$1"
  local document
  document="$(normalize_document "$2")"
  validate_project_document "$name" "$document"
  jq --null-input \
    --arg name "$(project_resource "$name")" \
    --arg document "$document"$'\n' \
    --argjson labels "$(project_pod_labels "$name" config)" \
    '{
      apiVersion: "v1",
      kind: "ConfigMap",
      metadata: {name: $name, labels: $labels},
      data: {"project.yaml": $document}
    }' | kube apply --filename - >/dev/null
}

# Print the names of the executables in a directory, one per line
executable_names() {
  local path
  for path in "$1"/*; do
    [[ -f "$path" && -x "$path" ]] && echo "${path##*/}"
  done
  return 0
}

# Print the errors of a project definition in YAML, one per line
project_definition_errors() {
  local text="$1"
  local json
  if ! json="$(printf '%s\n' "$text" | yaml_to_json 2>&1)"; then
    echo "invalid YAML: $(printf '%s' "$json" | tr '\n' ' ')"
    return
  fi
  local adapters
  adapters="$(executable_names "$ADAPTERS_PATH" | lines_to_json)"
  jq --raw-output --argjson adapters "$adapters" \
    '
    def check_hooks(where; $names):
      if type != "object" then ["\(where): expected a mapping"]
      else
        . as $hooks
        | [keys[] | select(IN($names[]) | not) | "\(where): unknown field: \(.)"]
        + [$names[] | select(. as $name | $hooks | has($name) and (.[$name] | type) != "string") | "\(where).\(.): expected a string"]
      end;
    def check_path(where):
      if type != "string" then ["\(where): expected a string"]
      elif . == "." then []
      elif . == "" or startswith("/") or endswith("/") or (split("/") | any(. == "" or . == "." or . == ".." or . == ".git" or . == ".jj"))
      then ["\(where): expected a relative path without empty, \".\", \"..\", \".git\" or \".jj\" components"]
      else [] end;
    def nested(a; b): (b | startswith(a + "/"));
    if type != "object" then ["the document must be a mapping"]
    else
      [keys[] | select(IN("env", "secrets", "hooks", "checkouts") | not) | "unknown field: \(.)"]
      + (if has("env") then
          if (.env | type) != "object" then ["env: expected a mapping"]
          else
            [.env | to_entries[] | select(.key | test("^[A-Za-z_][A-Za-z0-9_]*$") | not) | "env.\(.key): invalid env var name"]
            + [.env | to_entries[] | select(.value | type != "string") | "env.\(.key): expected a string"]
          end
        else [] end)
      + (if has("secrets") then
          if (.secrets | type) != "array" then ["secrets: expected a list"]
          else
            [.secrets | to_entries[] | select((.value | type) != "string" or (.value | test("^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$") | not))
              | "secrets[\(.key)]: expected a Secret name"]
          end
        else [] end)
      + (if has("hooks") then .hooks | check_hooks("hooks"; ["sync", "startup", "shutdown"]) else [] end)
      + (if has("checkouts") then
          if (.checkouts | type) != "array" then ["checkouts: expected a list"]
          else
            (.checkouts | to_entries | map(
              .key as $index | .value as $checkout | "checkouts[\($index)]" as $where
              | if ($checkout | type) != "object" then ["\($where): expected a mapping"]
                else
                  [$checkout | keys[] | select(IN("path", "vcs", "url", "hooks", "options") | not) | "\($where): unknown field: \(.)"]
                  + [("path", "vcs", "url") as $field | select($checkout | has($field) | not) | "\($where): missing field: \($field)"]
                  + (if $checkout | has("path") then $checkout.path | check_path("\($where).path") else [] end)
                  + (if ($checkout | has("vcs")) and (($checkout.vcs | type) != "string" or ($adapters | index($checkout.vcs) | not))
                     then ["\($where).vcs: expected one of: \($adapters | join(", "))"] else [] end)
                  + (if ($checkout | has("url")) and (($checkout.url | type) != "string" or $checkout.url == "")
                     then ["\($where).url: expected a non-empty string"] else [] end)
                  + (if $checkout | has("hooks") then $checkout.hooks | check_hooks("\($where).hooks"; ["sync"]) else [] end)
                  + (if ($checkout | has("options")) and ($checkout.options | type) != "object"
                     then ["\($where).options: expected a mapping"] else [] end)
                end
            ) | add // [])
            + ([.checkouts[] | objects | .path | strings] as $paths
              | if ($paths | index(".")) != null and (.checkouts | length) > 1
                then ["checkouts: a checkout at \".\" (the project root) must be the only checkout"] else [] end)
            + ([.checkouts[] | objects | .path | strings] as $paths
              | [range(0; $paths | length) as $i | range(0; $paths | length) as $j
                | select($i < $j)
                | $paths[$i] as $a | $paths[$j] as $b
                | if $a == $b then "checkouts: duplicate path: \($a)"
                  elif nested($a; $b) or nested($b; $a) then "checkouts: nested paths: \($a) and \($b)"
                  else empty end])
          end
        else [] end)
    end
    | .[]
    ' <<<"$json"
  local index vcs options
  while IFS=$'\t' read -r index vcs options; do
    "$ADAPTERS_PATH/$vcs" validate-options "$options" | sed "s/^/checkouts[$index].options: /"
  done < <(jq --raw-output --argjson adapters "$adapters" '
    if type == "object" and (.checkouts | type) == "array" then
      .checkouts | to_entries[]
      | select((.value | type) == "object" and (.value.options | type) == "object" and (.value.vcs as $vcs | $adapters | index($vcs)) != null)
      | [.key, .value.vcs, (.value.options | tojson)] | join("\t")
    else empty end
  ' <<<"$json")
}

# Print the errors of the file rules in the line format of document_files_lines, one per line
files_rules_errors() {
  local text="$1"
  local line_number=0 line pattern strategy extra malformed=false
  while IFS= read -r line || [[ -n "$line" ]]; do
    line_number=$((line_number + 1))
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    read -r pattern strategy extra <<<"$line"
    if [[ -z "$strategy" || "$strategy" == \#* || ( -n "$extra" && "$extra" != \#* ) ]]; then
      echo "line $line_number: expected \"<pattern> <strategy> [# <comment>]\""
      malformed=true
    fi
  done <<<"$text"
  [[ "$malformed" == false ]] || return 0
  files_list_errors "$(files_lines_to_yaml "$text" | yq --output-format=json '.')"
}

# Print the errors of the project state entries in the line format of document_state_lines, one per line
state_rules_errors() {
  local text="$1"
  local line_number=0 line name pattern strategy extra malformed=false
  while IFS= read -r line || [[ -n "$line" ]]; do
    line_number=$((line_number + 1))
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    read -r name pattern strategy extra <<<"$line"
    [[ -z "$pattern" || "$pattern" == \#* ]] && continue
    if [[ -z "$strategy" || "$strategy" == \#* || ( -n "$extra" && "$extra" != \#* ) ]]; then
      echo "line $line_number: expected \"<name> [<pattern> <strategy>] [# <comment>]\""
      malformed=true
    fi
  done <<<"$text"
  [[ "$malformed" == false ]] || return 0
  state_list_errors "$(state_lines_to_yaml "$text" | yq --output-format=json '.')"
}

# Return 0 if a project document has a "state" key
document_has_state() {
  [[ "$(yq 'has("state")' <<<"$1")" == true ]]
}

# jq function that prints the errors of a list of file rules: rule_list_errors(<where>)
# The input is the list. The function needs the variables $strategies, $rs and $us.
# shellcheck disable=SC2016
RULE_LIST_ERRORS_JQ='
  def rule_list_errors($list_where):
    if type != "array" then ["\($list_where): expected a list"]
    else
      to_entries | map(
        .key as $index | .value as $rule | "\($list_where)[\($index)]" as $where
        | if ($rule | type) != "object" then ["\($where): expected a mapping"]
          else
            [$rule | keys[] | select(IN("pattern", "strategy") | not) | "\($where): unknown field: \(.)"]
            + [("pattern", "strategy") as $field | select($rule | has($field) | not) | "\($where): missing field: \($field)"]
            + (if $rule | has("pattern") then
                $rule.pattern as $pattern
                | if ($pattern | type) != "string" or $pattern == "" then ["\($where).pattern: expected a non-empty string"]
                  elif $pattern | test("\\s") then ["\($where).pattern: patterns cannot contain whitespace: \($pattern)"]
                  elif $pattern | startswith("!") then ["\($where).pattern: negated patterns are not supported: \($pattern)"]
                  elif $pattern == "/" or ($pattern | contains($rs) or contains($us)) then ["\($where).pattern: invalid pattern: \($pattern)"]
                  else [] end
              else [] end)
            + (if $rule | has("strategy") then
                $rule.strategy as $strategy
                | if ($strategy | type) != "string" or $strategy == "" then ["\($where).strategy: expected a non-empty string"]
                  elif ($strategies | index($strategy)) == null then ["\($where).strategy: unknown strategy: \($strategy)"]
                  else [] end
              else [] end)
          end
      ) | add // []
    end;
'

# Print the errors of the "files" key of a project document, given as JSON, one per line
files_list_errors() {
  local strategies
  strategies="$(executable_names "$STRATEGIES_PATH" | lines_to_json)"
  jq --raw-output --argjson strategies "$strategies" --arg rs "$RS" --arg us "$US" \
    "$RULE_LIST_ERRORS_JQ"' rule_list_errors("files") | .[]' <<<"$1"
}

# Print the errors of the "state" key of a project document, given as JSON, one per line
state_list_errors() {
  local strategies
  strategies="$(executable_names "$STRATEGIES_PATH" | lines_to_json)"
  jq --raw-output --argjson strategies "$strategies" --arg rs "$RS" --arg us "$US" \
    "$RULE_LIST_ERRORS_JQ"'
    if type != "array" then ["state: expected a list"]
    else
      (to_entries | map(
        .key as $index | .value as $entry | "state[\($index)]" as $where
        | if ($entry | type) != "object" then ["\($where): expected a mapping"]
          else
            [$entry | keys[] | select(IN("name", "files") | not) | "\($where): unknown field: \(.)"]
            + (if $entry | has("name") | not then ["\($where): missing field: name"]
              elif ($entry.name | type) != "string" or ($entry.name | test("^[A-Za-z0-9._-]+$") | not)
                or $entry.name == "." or $entry.name == ".."
              then ["\($where).name: expected a directory name of letters, digits, \".\", \"_\" and \"-\""]
              else [] end)
            + (if $entry | has("files") then $entry.files | rule_list_errors("\($where).files") else [] end)
          end
      ) | add // [])
      + ([.[] | objects | .name | strings] | group_by(.) | map(select(length > 1) | "state: duplicate name: \(.[0])"))
    end
    | .[]
  ' <<<"$1"
}

# Print the errors of a project document, one per line
project_document_errors() {
  local text="$1"
  local json
  if ! json="$(yq --output-format=json '.' <<<"$text" 2>&1)"; then
    echo "invalid YAML: $(printf '%s' "$json" | tr '\n' ' ')"
    return
  fi
  if [[ "$(jq --raw-output 'type' <<<"${json:-null}")" != object ]]; then
    echo "the document must be a mapping with the keys project and files"
    return
  fi
  jq --raw-output '
    [keys[] | select(IN("project", "files", "state") | not) | "unknown field: \(.)"]
    + [("project", "files") as $field | select(has($field) | not) | "missing field: \($field)"]
    | .[]
  ' <<<"$json"
  if jq --exit-status 'has("project")' <<<"$json" >/dev/null; then
    project_definition_errors "$(document_project_yaml "$text")" | sed 's/^/project: /'
  fi
  if jq --exit-status 'has("files")' <<<"$json" >/dev/null; then
    files_list_errors "$(jq '.files' <<<"$json")"
  fi
  if jq --exit-status 'has("state")' <<<"$json" >/dev/null; then
    state_list_errors "$(jq '.state' <<<"$json")"
  fi
}

# Return 0 if a strategy exists in the local strategies directory
is_strategy() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+$ && -f "$STRATEGIES_PATH/$1" && -x "$STRATEGIES_PATH/$1" ]]
}

# Exit with an error if a project document is not valid
validate_project_document() {
  local label="$1"
  local document="$2"
  local errors
  errors="$(project_document_errors "$document")"
  [[ -z "$errors" ]] && return 0
  log "Error: invalid config of project $label:"
  printf '%s\n' "$errors" | sed 's/^/  /' >&2
  exit 1
}

# Print the checkouts of a project definition as lines of "<path><TAB><vcs><TAB><url>"
definition_checkouts() {
  jq --raw-output '.checkouts // [] | .[] | [.path, .vcs, .url] | join("\t")' <<<"$1"
}

# Print a project template with an empty project definition and an empty rule list for the missing keys
fill_document_defaults() {
  printf '%s' "$1" | yq '.project = (.project // {"checkouts": []}) | .files = (.files // [])'
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

cmd_project_create() {
  local name="$1"
  validate_project_name "$name"
  [[ -n "$opt_storage" ]] || die "project create requires --storage <size> (e.g. --storage 50Gi)"
  [[ "$opt_storage" =~ $STORAGE_SIZE_PATTERN ]] || die "invalid storage size: $opt_storage"
  ! project_exists "$name" || die "project $name already exists"

  local document="$DEFAULT_PROJECT_DOCUMENT"
  if [[ -n "$opt_template" ]]; then
    local template_path="$opt_template" template_label="$opt_template"
    if [[ "$opt_template" == "-" ]]; then
      template_path="/dev/stdin"
      template_label="template from stdin"
    fi
    [[ -r "$template_path" ]] || die "template not found: $opt_template"
    local template
    template="$(cat "$template_path")" || die "failed to read template: $opt_template"
    document="$(fill_document_defaults "$template")" || die "$template_label is not valid YAML"
  fi
  validate_project_document "$name" "$document"
  local authorized_key_path="${opt_ssh_authorized_key:-$(default_ssh_public_key)}" authorized_key=""
  if [[ -n "$authorized_key_path" ]]; then
    authorized_key="$(read_public_key_file "$authorized_key_path")"
  fi

  log "Creating project $name with a $opt_storage volume"
  create_project_volume "$name" "$opt_storage"
  write_project_config "$name" "$document"
  write_project_authorized_keys "$name" "$authorized_key"
  if [[ -n "$authorized_key" ]]; then
    log "Authorized $authorized_key_path for SSH logins"
  else
    warn "no SSH public key found in ~/.ssh: SSH logins fail until you run \"dev project ssh-authorized-key add --project $name <file>\""
  fi
  generate_project_ssh_identity "$name"
  log_new_ssh_identity "$name"
  checkout_sync_hints "$name" "$(document_definition "$DEFAULT_PROJECT_DOCUMENT")" "$(document_definition "$document")"
  log "Run \"dev project start --project $name\" to start the project container"
}

create_project_volume() {
  local name="$1"
  local size="$2"
  jq --null-input \
    --arg name "$(project_resource "$name")" \
    --arg size "$size" \
    --argjson labels "$(project_pod_labels "$name" project)" \
    '{
      apiVersion: "v1",
      kind: "PersistentVolumeClaim",
      metadata: {name: $name, labels: $labels},
      spec: {accessModes: ["ReadWriteOnce"], resources: {requests: {storage: $size}}}
    }' | kube apply --filename - >/dev/null
}

# Print the requested size of the project volume, or nothing if it does not exist
project_volume_size() {
  kube get persistentvolumeclaim "$(project_resource "$1")" --output 'jsonpath={.spec.resources.requests.storage}' 2>/dev/null || true
}

# Print the names of the projects, one per line
project_names() {
  kube get configmaps --selector "$PROJECT_LABEL" \
    --output "jsonpath={range .items[*]}{.metadata.labels.dev\.project}{\"\\n\"}{end}" | sort
}

cmd_project_list() {
  local names
  names="$(project_names)"
  if [[ -z "$names" ]]; then
    log "Namespace $namespace has no projects"
    return
  fi
  local name state size
  {
    printf 'NAME\tCONTAINER\tSTORAGE\n'
    for name in $names; do
      if project_running "$name"; then
        state=running
      else
        state=stopped
      fi
      size="$(project_volume_size "$name")"
      printf '%s\t%s\t%s\n' "$name" "$state" "${size:-(no volume)}"
    done
  } | column -t -s $'\t'
}

cmd_project_show() {
  local name="$1"
  require_project "$name"
  project_document "$name"
}

# Open text in the editor until it passes validation, and print the result
# Usage: edit_until_valid <validator> <text>
edit_until_valid() {
  local validator="$1"
  local text="$2"
  local errors=""
  while true; do
    if [[ -n "$errors" ]]; then
      text="$(printf '%s\n' "$errors" | sed "s/^/$EDIT_ERROR_PREFIX/"; printf '%s\n' "$text")"
    fi
    text="$(printf '%s\n' "$text" | "$DOTFILES_PATH/bin/edit")" || die "the editor failed"
    text="$(printf '%s\n' "$text" | grep -vF "$EDIT_ERROR_PREFIX" || true)"
    errors="$("$validator" "$text")"
    [[ -n "$errors" ]] || break
    log "The config is not valid. Reopening the editor."
  done
  printf '%s\n' "$text"
}

cmd_project_edit() {
  local name="$1"
  require_project "$name"
  local document edited
  document="$(project_document "$name")"
  document="$(normalize_document "$document")"
  edited="$(edit_until_valid project_document_errors "$document")" || exit
  edited="$(normalize_document "$edited")"
  if [[ "$edited" == "$document" ]]; then
    log "No changes"
    return
  fi
  local definition edited_definition state_names edited_state_names deployment_changed=false
  definition="$(document_definition "$document")"
  edited_definition="$(document_definition "$edited")"
  state_names="$(document_state_names "$document")"
  edited_state_names="$(document_state_names "$edited")"
  if [[ "$edited_definition" != "$definition" || "$edited_state_names" != "$state_names" ]]; then
    deployment_changed=true
  fi
  if [[ "$deployment_changed" == true ]] \
    && deployment_change_restarts "$name" "$edited_definition" "$edited_state_names"; then
    diff -u --label "$name (stored)" --label "$name (edited)" <(print_text "$document") <(print_text "$edited") >&2 || true
    confirm_continue "This will restart the running container to apply the change: $name"
  fi
  write_project_config "$name" "$edited"
  log "Updated the config of $name"
  if [[ "$edited_definition" != "$definition" ]]; then
    checkout_sync_hints "$name" "$definition" "$edited_definition"
  fi
  if [[ "$deployment_changed" == true ]]; then
    regenerate_project_deployment "$name"
  fi
}

# Log how to apply the added or changed checkouts of an edited project definition
# Usage: checkout_sync_hints <project> <old-definition> <new-definition>, with JSON definitions
checkout_sync_hints() {
  local name="$1"
  local change path vcs url options
  while IFS=$'\t' read -r change path vcs url options; do
    case "$change" in
      sync)
        log "Checkout $path is new or has new options. Sync it with:"
        log "  dev project checkout sync --project $name --path $path"
        ;;
      url)
        log "The URL of checkout $path changed. Point a remote of the repository at $url"
        log "(\"git remote set-url\" or \"jj git remote set-url\") and sync it with:"
        log "  dev project checkout sync --project $name --path $path"
        log "Or delete the checkout and clone it again:"
        checkout_replace_hint "$name" "$path" "$vcs" "$url" "$options"
        ;;
      vcs)
        log "The VCS of checkout $path changed to $vcs. Convert the repository (e.g. with"
        log "\"jj git init --colocate\") and sync it with:"
        log "  dev project checkout sync --project $name --path $path"
        log "Or delete the checkout and clone it again:"
        checkout_replace_hint "$name" "$path" "$vcs" "$url" "$options"
        ;;
    esac
  done < <(checkout_changes "$2" "$3")
}

# Print "<change> TAB <path> TAB <vcs> TAB <url> TAB <options>" for each added or changed checkout
# of a new project definition, where <change> is "vcs", "url" or "sync" (added, or new options)
checkout_changes() {
  jq --raw-output --null-input --argjson old "$1" --argjson new "$2" '
    ($old.checkouts // []) as $before
    | $new.checkouts // [] | .[]
    | . as $checkout
    | ($before | map(select(.path == $checkout.path)) | first) as $previous
    | if $previous == null then "sync"
      elif $previous.vcs != .vcs then "vcs"
      elif $previous.url != .url then "url"
      elif ($previous.options // {}) != (.options // {}) then "sync"
      else empty end
    | [., $checkout.path, $checkout.vcs, $checkout.url, ($checkout.options // {} | tojson)] | join("\t")
  '
}

checkout_replace_hint() {
  local name="$1"
  local path="$2"
  local vcs="$3"
  local url="$4"
  local options="$5"
  local add="dev project checkout add --project $name --path $path --vcs $vcs --url $url"
  local quote="'\\''"
  [[ "$options" == '{}' ]] || add+=" --options '${options//\'/$quote}'"
  log "  dev project checkout remove --project $name --path $path && $add"
}

cmd_project_delete() {
  local name="$1"
  require_project "$name"
  if [[ "$opt_keep_volume" == false ]]; then
    confirm_deletion "This will permanently delete project $name and its volume in namespace $namespace"
  fi
  local identity_key
  identity_key="$(project_ssh_identity_public_key "$name")"
  log "Deleting project $name"
  kube delete deployment "$(project_resource "$name")" --ignore-not-found --wait >&2
  kube delete pod "$(project_helper_pod "$name")" --ignore-not-found --wait=false >&2
  kube delete service "$(project_ssh_service "$name")" --ignore-not-found >&2
  kube delete secret "$(project_secret "$name")" "$(project_ssh_identity_secret "$name")" \
    "$(project_ssh_authorized_keys_secret "$name")" --ignore-not-found >&2
  kube delete configmap "$(project_resource "$name")" --ignore-not-found >&2
  if [[ "$opt_keep_volume" == false ]]; then
    kube delete persistentvolumeclaim "$(project_resource "$name")" --ignore-not-found --wait >&2
  else
    log "Keeping the volume $(project_resource "$name")"
  fi
  if [[ -n "$(setting "ssh-port.$name")" ]]; then
    unset_setting "ssh-port.$name"
    save_settings
  fi
  unregister_ssh_host "$name"
  if [[ -n "$identity_key" ]]; then
    log "Remove the SSH identity of $name from remote git hosts:"
    log "  $identity_key"
  fi
}

cmd_project_start() {
  local name="$1"
  require_project "$name"
  require_image
  if [[ -n "$opt_ssh_port" ]]; then
    [[ "$opt_ssh_port" =~ ^[0-9]+$ ]] || die "invalid SSH port: $opt_ssh_port"
    set_setting "ssh-port.$name" "$opt_ssh_port"
  fi
  local document
  document="$(project_document "$name")"
  validate_project_document "$name" "$document"
  [[ -n "$(project_volume_size "$name")" ]] || die "project $name has no volume $(project_resource "$name")"

  save_settings
  local tag
  tag="$(setting image-tag)"
  if ! uses_node_image_store && ! registry_tags | grep -qxF "$tag"; then
    die "the registry does not contain dev:$tag (the registry loses its images when it restarts): run \"dev image build\""
  fi
  if deployment_change_restarts "$name" "$(document_definition "$document")" "$(document_state_names "$document")"; then
    log "Restarting the project container of $name to apply the changed settings"
    with_shutdown_hook_output "$name" apply_project_deployment "$name" 1
  else
    apply_project_deployment "$name" 1
  fi
  apply_project_ssh_service "$name"
  wait_for_project_container "$name"
  register_ssh_host "$name"
  report_startup_hook "$name"
  log_project_startup "$name"
}

log_project_startup() {
  local name="$1"
  log "The project container of $name is running"
  log "  Shell:  dev project shell --project $name$(global_options_hint)"
  log "  SSH:    ssh $(ssh_host_alias "$name")"
}

# Print the global options of this invocation, for the hints that start and restart print
global_options_hint() {
  local hint=""
  [[ -n "$kubeconfig" ]] && hint+=" --kubeconfig $(shell_quote "$kubeconfig")"
  [[ -n "$context" ]] && hint+=" --context $(shell_quote "$context")"
  [[ "$namespace_from_option" == true ]] && hint+=" --namespace $(shell_quote "$namespace")"
  echo "$hint"
}

# Scale the Deployment of a project to zero, and wait until its pods are gone
stop_project_container() {
  local name="$1"
  [[ -n "$(project_replicas "$name")" ]] || return 0
  log "Stopping the project container of $name"
  with_shutdown_hook_output "$name" kube scale deployment "$(project_resource "$name")" --replicas=0 >/dev/null
  kube wait --for=delete pod --selector "$PROJECT_LABEL=$name,app.kubernetes.io/component=workspace" --timeout=5m >/dev/null 2>&1 || true
}

cmd_project_stop() {
  local name="$1"
  require_project "$name"
  if ! project_running "$name"; then
    log "The project container of $name is not running"
    return
  fi
  stop_project_container "$name"
  log "The volume and the config of $name remain. Run \"dev project start --project $name\" to start it again."
}

cmd_project_restart() {
  local name="$1"
  require_project "$name"
  project_running "$name" || die "the project container of $name is not running: run \"dev project start --project $name\""
  log "Restarting the project container of $name"
  with_shutdown_hook_output "$name" replace_project_container "$name"
  wait_for_project_container "$name"
  report_startup_hook "$name"
  log_project_startup "$name"
}

# Apply the Deployment of a project, and replace its container
replace_project_container() {
  local name="$1"
  apply_project_deployment "$name" 1
  kube rollout restart "deployment/$(project_resource "$name")" >/dev/null
}

require_running_project() {
  local name="$1"
  validate_project_name "$name"
  project_running "$name" || die "the project container of $name is not running: run \"dev project start --project $name\""
}

cmd_project_shell() {
  local name="$1"
  require_running_project "$name"
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" exec --stdin --tty \
    "deployment/$(project_resource "$name")" --container dev -- \
    env "TERM=${TERM:-xterm-256color}" "COLORTERM=${COLORTERM:-}" \
    zsh -c 'cd "$DEV_PROJECT_ROOT" && exec zsh --login'
}

cmd_project_port_forward() {
  local name="$1"
  shift
  require_running_project "$name"
  local port
  for port in "$@"; do
    [[ "$port" =~ ^[0-9]+(:[0-9]+)?$ ]] || die "invalid port: $port (expected <port> or <local>:<remote>)"
  done
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" port-forward \
    --address "$opt_address" "deployment/$(project_resource "$name")" "$@"
}

cmd_project_logs() {
  local name="$1"
  validate_project_name "$name"
  local args=(logs "deployment/$(project_resource "$name")" --container "$opt_container")
  [[ "$opt_follow" == true ]] && args+=(--follow)
  exec kubectl ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" "${args[@]}"
}

cmd_project_proxy() {
  local name="$1"
  validate_project_name "$name"
  start_clipboard_servers
  exec "${DEV_KUBECTL:-kubectl}" ${kube_args[@]+"${kube_args[@]}"} --namespace "$namespace" exec --stdin \
    "deployment/$(project_resource "$name")" --container dev -- nc localhost "$SSHD_PORT"
}
