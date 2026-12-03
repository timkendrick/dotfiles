# Helpers for the configuration directories of the dotfiles

# Return 0 if a file applies to the current operating system
# A file named <name>.<os>.<extension> (e.g. brew.darwin.zsh) applies only to the named operating system
# (darwin or linux). All other files apply to every operating system.
dotfiles_is_current_os_file() {
    emulate -L zsh
    local stem="${${1:t}%.*}"
    [[ "$stem" == *.* ]] || return 0
    local file_os="${stem##*.}"
    [[ "$file_os" != (darwin|linux) || "$file_os" == "${OSTYPE%%[0-9-]*}" ]]
}

# Set reply to the files of a directory with an extension, in name order, including hidden files
# The files that do not apply to the current operating system are left out.
# Usage: dotfiles_os_files <directory> <extension>
dotfiles_os_files() {
    emulate -L zsh
    local file
    reply=()
    for file in "$1"/*."$2"(ND); do
        dotfiles_is_current_os_file "$file" && reply+=("$file")
    done
    return 0
}
