#!/usr/bin/env bash
# Fuzzy-pick a host from the sshl cache and jump to its tab.
# Runs in a floating pane from the Ctrl+b H key.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"
load_config
require fzf
read_cache

pick=$(for ip in "${ips[@]}"; do printf '%-18s %s\n' "$ip" "${cached_name[$ip]:--}"; done \
    | fzf --prompt='host> ' --height=100% --reverse --no-sort) || exit 0

ip=$(awk '{print $1}' <<<"$pick")
# Target the tab by id, not by name: two hosts can share a short hostname.
id="$(tab_id_for_ip "$ip")"
if [[ -n "$id" ]]; then
    zj action go-to-tab-by-id "$id"
else
    echo "Host '$(resolve_hostname "$ip")' has no tab. Use Ctrl+b S to rescan." >&2
    sleep 2
fi
