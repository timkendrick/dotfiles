# Start dev container login shells in the project root by default
if [[ -n "${DEV_PROJECT_ROOT:-}" && "$PWD" == "$HOME" ]]; then
    cd "$DEV_PROJECT_ROOT"
fi
