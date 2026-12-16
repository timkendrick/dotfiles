alias git-select-branch="git branch | sed 's/^\\** *//' | fzf"
alias git-default-branch="git ls-remote --symref origin HEAD | grep '^ref: ' | awk '{ print \$2 }' | sed 's|^refs/heads/||'"
