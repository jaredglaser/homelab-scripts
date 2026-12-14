#!/usr/bin/env bash
# A choose list of the host tabs. Picking one goes to its tab.
# Runs in a floating pane from Ctrl+b H or the right-click menu.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"
load_config
read_cache

session_name="${ZELLIJ_SESSION_NAME:-$session_name}"

popup_jump() {
    local items="" pos id ip
    while IFS=$'\t' read -r pos id ip; do
        items+="$id"$'\t'"$(resolve_hostname "$ip")  $ip"$'\n'
    done < <(host_tabs)
    [[ -n "$items" ]] || return 0

    local pick rc=0
    pick=$(printf '%s' "$items" | sshl_prompt choose --labels --title "Jump to host") || rc=$?
    (( rc == 0 )) || return 0
    # The id was read just now, and two hosts can share a short hostname,
    # so the tab is named by id, not by name.
    if [[ "$pick" =~ ^[0-9]+$ ]]; then zj action go-to-tab-by-id "$pick"; fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then popup_jump; fi
