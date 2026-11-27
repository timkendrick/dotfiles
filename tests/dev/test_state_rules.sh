# shellcheck shell=bash
# Tests of the state config and the state rule matching

# Create a rule file in a test state config
state_rule() {
  local pattern="$1"
  local strategy="$2"
  mkdir -p "state/$(dirname "$pattern")"
  ln -s "$STRATEGIES_PATH/$strategy" "state/$pattern"
}

match_paths() {
  write_state_rules rules
  printf "%s$RS" "$@" | match_state_rules rules | show_records
}

test_state_rules_precedence() {
  STATE_CONFIG_PATH="$PWD/state"
  state_rule zsh/history zsh-history
  state_rule 'dev/**' exclude
  state_rule 'nvim/*.log' exclude
  state_rule 'nvim/**' left
  state_rule 'nvim/shada/main.shada' right
  local output
  output="$(match_paths zsh/history dev/sshd/key nvim/lsp.log nvim/shada/main.shada nvim/other other/x)"
  assert_eq "zsh/history|5
dev/sshd/key|1
nvim/lsp.log|3
nvim/shada/main.shada|4
nvim/other|2
other/x|none" "$output"
}

test_state_rules_ambiguous_globs() {
  STATE_CONFIG_PATH="$PWD/state"
  state_rule 'a/x*' left
  state_rule 'a/*.log' right
  assert_eq "a/x.log|ambiguous:a/*.log,a/x*" "$(match_paths a/x.log)"
}

test_state_rules_double_star_inside() {
  STATE_CONFIG_PATH="$PWD/state"
  state_rule 'a/**/b.txt' left
  assert_eq "a/b.txt|1
a/x/y/b.txt|1
a/x/c.txt|none" "$(match_paths a/b.txt a/x/y/b.txt a/x/c.txt)"
}

test_state_rules_strategy_names() {
  STATE_CONFIG_PATH="$PWD/state"
  state_rule zsh/history zsh-history
  mkdir -p state/custom
  printf '#!/bin/sh\nexit 2\n' >state/custom/file
  chmod +x state/custom/file
  write_state_rules rules
  local names
  names="$(tr "$RS" '\n' <rules | cut -d "$US" -f1,2 | sort)"
  assert_eq "custom/file${US}custom
zsh/history${US}zsh-history" "$names"
}

test_state_config_errors() {
  STATE_CONFIG_PATH="$PWD/state"
  mkdir -p state/empty
  assert_status 1 write_state_rules rules
  rm -r state/empty
  mkdir -p 'state/a*'
  assert_status 1 persisted_state_dirs
  rm -r 'state/a*'
  printf 'x' >state/top
  assert_status 1 persisted_state_dirs
}

test_state_config_of_the_dotfiles() {
  assert_eq "dev
github-copilot
node
ssh
zsh" "$(persisted_state_dirs)"
  write_state_rules rules
  local index
  index="$(printf "%s$RS" dev/sshd/ssh_host_ed25519_key | match_state_rules rules | show_records | cut -d"|" -f2)"
  assert_eq "dev/**" "$(tr "$RS" "\n" <rules | sed -n "${index}p" | cut -d "$US" -f1)"
}
