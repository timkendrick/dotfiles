# herdr-automatic-rename shell hooks (zsh-env/herdr.env sets the plugin configuration)
if [[ -n ${HERDR_PANE_ID:-} && -z ${SANDBOX:-} ]]; then
  for _f in ${HOME}/.config/herdr/plugins/github-installations/herdr-automatic-rename-*/*/checkout/shell/hook.zsh(N); do
    source $_f; break
  done
fi

alias herdr-machine-id="LABEL=\"\$(herdr machine list --json | jq --raw-output '.[].label' | fzf)\" && herdr machine list --json | jq --raw-output '.[] | select(.label==\"'\"\$LABEL\"'\") | .id'"
alias herdr-rename-machine="LABEL=\"\$(herdr machine list --json | jq --raw-output '.[].label' | fzf)\" && ID=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.label==\"'\"\$LABEL\"'\") | .id')\" && herdr machine rename \"\$ID\" --label \"\$(echo \"\$LABEL\" | edit)\""
alias herdr-enable-machine="LABEL=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.enabled==false) | .label' | fzf)\" && ID=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.label==\"'\"\$LABEL\"'\") | .id')\" && herdr machine enable \"\$ID\""
alias herdr-disable-machine="LABEL=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.enabled==true) | .label' | fzf)\" && ID=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.label==\"'\"\$LABEL\"'\") | .id')\" && herdr machine disable \"\$ID\""
alias herdr-reconnect-machine="LABEL=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.enabled==true) | .label' | fzf)\" && ID=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.label==\"'\"\$LABEL\"'\") | .id')\" && herdr machine reconnect \"\$ID\""
alias herdr-remove-machine="LABEL=\"\$(herdr machine list --json | jq --raw-output '.[].label' | fzf)\" && ID=\"\$(herdr machine list --json | jq --raw-output '.[] | select(.label==\"'\"\$LABEL\"'\") | .id')\" && herdr machine remove \"\$ID\""
