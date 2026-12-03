nocolor() {
  # Strip ANSI escape sequences
  sed -e 's/\x1b\[[0-9;]*m//g'
}

# Print a prompt fragment that reserves <width> columns and draws <text> over
# them, so zsh's cursor position is correct however wide the terminal renders <text>
_pad_to_width() {
  local text="${1:?}" width="${2:?}"
  print -rn -- "${(l:width:)}%{"$'\e7\e['"${width}D${text}"$'\e8'"%}"
}

# Print an emoji at a fixed 2-character width, regardless of whether the terminal
# usually renders the emoji at one or two columns wide
_fixed_width_emoji() {
  _pad_to_width "${1:?}" 2
}
