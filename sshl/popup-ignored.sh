#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"
load_config

# A choose list of the ignored hosts. A ticked host leaves the ignored list,
# so the next scan offers it again. No tab is added now.
popup_ignored() {
    read_ignored

    if [[ ${#ignored_ips[@]} -eq 0 ]]; then
        sshl_prompt notify "No ignored hosts." --at bottom-right --no-pane-name --timeout 5s || true
        return 0
    fi

    local items="" ip
    for ip in "${ignored_ips[@]}"; do
        items+="$ip"$'\t'"$ip  ${ignored_name[$ip]:--}"$'\n'
    done

    local result rc=0
    result=$(printf '%s' "$items" | sshl_prompt choose --multi --labels --title "Ticked hosts are offered by the next scan") || rc=$?
    if (( rc != 0 )); then
        (( rc == 1 )) || echo "Error: the ignored list did not open (zellij prompt exited with status $rc)." >&2
        echo "No changes." >&2
        return 0
    fi

    local -A unignore=()
    local line
    while IFS= read -r line; do
        valid_ip "$line" && unignore["$line"]=1
    done <<<"$result"
    if (( ${#unignore[@]} == 0 )); then
        echo "Nothing selected." >&2
        return 0
    fi

    # Re-read under the lock, since a scan may have changed the list while
    # the prompt was open.
    if ! lock_cache; then
        echo "Error: $CACHE_FILE is locked by another sshl step. Try again in a moment." >&2
        sleep 2.5
        return 1
    fi
    read_ignored
    local -a new_ignored_ips=()
    for ip in "${ignored_ips[@]}"; do
        if [[ -n "${unignore[$ip]:-}" ]]; then
            unset 'ignored_name[$ip]'
        else
            new_ignored_ips+=("$ip")
        fi
    done
    ignored_ips=("${new_ignored_ips[@]}")
    if ! write_ignored; then
        unlock_cache
        echo "Error: failed to write $IGNORED_FILE. No changes saved." >&2
        sleep 2.5
        return 1
    fi
    unlock_cache
    echo "Un-ignored ${#unignore[@]} host(s)." >&2
    sleep 1.2
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then popup_ignored; fi
