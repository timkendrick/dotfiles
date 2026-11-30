# Trust the project root of a dev container, so that pi loads its project resources without asking

if [[ -n "${DEV_PROJECT_ROOT:-}" ]]; then
  if [[ -d "$DEV_PROJECT_ROOT" ]]; then
    merge_json "$HOME/.pi/agent/trust.json" <(
      jq -n --arg root "$(realpath "$DEV_PROJECT_ROOT")" '{ ($root): true }'
    )
  else
    log "Skipping pi project trust: $DEV_PROJECT_ROOT does not exist"
  fi
fi
