# Load the environment of the dotfiles again in login shells
# On macOS, /etc/zprofile runs path_helper after .zshenv. path_helper moves the system directories in
# front of the directories that zsh-path adds to the front of PATH.
source "${${(%):-%x}:a:h}/.zshenv"
