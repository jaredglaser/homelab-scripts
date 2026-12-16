#!/usr/bin/env bash
# Reruns the exited panes of the host whose tab holds this floating pane,
# as pressing Enter in each would. Runs from Ctrl+b R or the right-click menu.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"
load_config
read_cache

session_name="${ZELLIJ_SESSION_NAME:-$session_name}"

popup_reconnect() {
    local tab pane
    tab="$(pane_tab_id "${ZELLIJ_PANE_ID:-}")"
    [[ -n "$tab" ]] || return 0
    local -a panes=()
    mapfile -t panes < <(exited_host_panes "$tab")
    if (( ${#panes[@]} == 0 )); then
        local ip
        ip="$(host_tabs | awk -F'\t' -v tab="$tab" '!f && $2 == tab {print $3; f = 1}')"
        [[ -n "$ip" ]] || return 0
        sshl_prompt notify "$(resolve_hostname "$ip"): nothing to reconnect. Both panes are still running." --at bottom-right --no-pane-name --timeout 5s || true
        return 0
    fi
    for pane in "${panes[@]}"; do
        zj action send-keys -p "$pane" Enter
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then popup_reconnect; fi
