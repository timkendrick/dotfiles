# Prompt modifier: append space separator if the prompt ends with a zero-width
# %{...%} sequence (e.g. a padded emoji) or a non-ascii character
_prompt_separator() {
  local prompt="$1"
  local suffix=""
  local expanded="${(%)prompt}"
  local last_char="${expanded[-1]}"
  if [[ "$prompt" == *'%}' ]] || [[ -n "$last_char" && "$last_char" != [[:ascii:]] ]]; then
    suffix=" "
  fi
  print -n "${prompt}${suffix}"
}
