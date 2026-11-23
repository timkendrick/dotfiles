# shellcheck shell=bash
# Tests of the merge strategies

strategy() {
  "$STRATEGIES_PATH/$1" "${@:2}"
}

test_strategy_left_and_right() {
  printf 'L\n' >left
  printf 'R\n' >right
  assert_eq L "$(strategy left left right)"
  assert_eq R "$(strategy right left right)"
  assert_status 3 strategy left "" right
  assert_status 3 strategy right left ""
}

test_strategy_else_variants() {
  printf 'L\n' >left
  printf 'R\n' >right
  assert_eq R "$(strategy left-else-right "" right)"
  assert_eq L "$(strategy left-else-right left right)"
  assert_eq L "$(strategy right-else-left left "")"
  assert_eq R "$(strategy right-else-left left right)"
}

test_strategy_exclude() {
  printf 'L\n' >left
  assert_status 2 strategy exclude left ""
}

test_strategy_concat() {
  printf 'a\nb' >left
  printf 'b\nc\n' >right
  assert_eq $'a\nb\nb\nc' "$(strategy concat-left left right)"
  assert_eq $'b\nc\na\nb' "$(strategy concat-right left right)"
  assert_eq $'a\nb\nc' "$(strategy concat-dedupe-left left right)"
  assert_eq $'b\nc\na' "$(strategy concat-dedupe-right left right)"
  assert_eq $'b\nc' "$(strategy concat-dedupe-left "" right)"
}

test_strategy_zsh_history() {
  printf ': 100:0;ls\n: 300:0;echo a\\\nb\n: 500:0;git status\n' >left
  printf ': 200:0;pwd\n: 300:0;echo a\\\nb\n: 400:0;make\n' >right
  assert_eq $': 100:0;ls\n: 200:0;pwd\n: 300:0;echo a\\\nb\n: 400:0;make\n: 500:0;git status' \
    "$(strategy zsh-history left right)"
  assert_eq "$(cat right)" "$(strategy zsh-history "" right)"
}

test_strategy_invalid_arguments() {
  assert_status 1 strategy left
  assert_status 1 strategy left "" ""
  assert_status 0 strategy left --help
}
