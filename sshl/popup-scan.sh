#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"
load_config

# Runs nmap and opens a choose list: the hosts that have a tab come ticked,
# new ones unticked. The ticked hosts are the ones that get a tab. Unticking
# a host closes its tab and ignores it, so the next scan does not offer it.
# A saved host with no tab stays saved when left unticked, so --rebuild
# still brings back a tab closed by hand.
popup_scan() {
    require nmap
    read_cache
    read_ignored
    scan_subnet

    local -A in_cache=() in_ignored=()
    local ip
    for ip in "${ips[@]}";         do in_cache["$ip"]=1; done
    for ip in "${ignored_ips[@]}"; do in_ignored["$ip"]=1; done

    local -a new_ips=()
    for ip in "${discovered_ips[@]}"; do
        [[ -n "${in_cache[$ip]:-}" || -n "${in_ignored[$ip]:-}" ]] && continue
        new_ips+=("$ip")
    done

    if (( ${#new_ips[@]} == 0 )); then
        sshl_prompt notify "Scan of $subnet found no new hosts." --at bottom-right --no-pane-name --timeout 10s || true
    fi
    if (( ${#ips[@]} + ${#new_ips[@]} == 0 )); then
        return 0
    fi

    local -A has_tab=()
    local _pos _tid
    while IFS=$'\t' read -r _pos _tid ip; do has_tab["$ip"]=1; done < <(host_tabs)

    local -a args=(choose --multi --labels --title "Ticked hosts get a tab")
    local items="" name
    for ip in "${ips[@]}"; do
        if [[ -n "${has_tab[$ip]:-}" ]]; then
            args+=(--selected "$ip")
            items+="$ip"$'\t'"$ip  $(resolve_hostname "$ip")"$'\n'
        else
            items+="$ip"$'\t'"$ip  $(resolve_hostname "$ip")  (no tab)"$'\n'
        fi
    done
    for ip in "${new_ips[@]}"; do
        name="${discovered_name[$ip]:-}"
        items+="$ip"$'\t'"$ip  ${name:--}  (new)"$'\n'
    done

    local result rc=0
    result=$(printf '%s' "$items" | sshl_prompt "${args[@]}") || rc=$?
    if (( rc != 0 )); then
        (( rc == 1 )) || echo "Error: the scan list did not open (zellij prompt exited with status $rc)." >&2
        echo "No changes." >&2
        return 0
    fi

    local -A ticked=()
    local line
    while IFS= read -r line; do
        valid_ip "$line" && ticked["$line"]=1
    done <<<"$result"

    # A cached host whose tab was closed by hand comes unticked. Ticking it
    # opens its tab again, and leaving it unticked keeps it cached.
    local -a to_add=() to_remove=() to_reopen=()
    for ip in "${ips[@]}"; do
        if [[ -n "${has_tab[$ip]:-}" ]]; then
            [[ -z "${ticked[$ip]:-}" ]] && to_remove+=("$ip")
        else
            [[ -n "${ticked[$ip]:-}" ]] && to_reopen+=("$ip")
        fi
    done
    for ip in "${new_ips[@]}"; do [[ -n "${ticked[$ip]:-}" ]] && to_add+=("$ip"); done

    apply_scan_diff to_add to_remove to_reopen
}

# The first run has no session yet to open a list in, so it keeps every host
# the scan found that is not ignored. Ctrl+b S then removes any of them.
bootstrap_scan() {
    require nmap
    read_cache
    read_ignored
    scan_subnet

    local -A in_ignored=()
    local ip
    for ip in "${ignored_ips[@]}"; do in_ignored["$ip"]=1; done
    local -a to_add=() to_remove=()
    for ip in "${discovered_ips[@]}"; do
        [[ -n "${in_ignored[$ip]:-}" ]] || to_add+=("$ip")
    done
    if (( ${#discovered_ips[@]} == 0 )); then
        echo "No hosts to add. Check the subnet= line in $CONFIG_FILE." >&2
        return 0
    fi
    if (( ${#to_add[@]} == 0 )); then
        echo "No hosts to add: every host found is in $IGNORED_FILE." >&2
        return 0
    fi
    apply_scan_diff to_add to_remove
    echo "Added every host found: $(format_host_list "${to_add[@]}"). Press Ctrl+b S in the session to remove any." >&2
}

apply_scan_diff() {
    local -n _to_add=$1
    local -n _to_remove=$2
    local -a _no_reopen=()
    local -n _to_reopen=${3:-_no_reopen}

    if (( ${#_to_add[@]} == 0 && ${#_to_remove[@]} == 0 && ${#_to_reopen[@]} == 0 )); then
        echo "No changes." >&2
        return 0
    fi

    # Read the cache again under its lock, so a tab dragged while the
    # picker was open keeps its new place.
    if ! lock_cache; then
        echo "Error: $CACHE_FILE is locked by another sshl step. Try again in a moment." >&2
        return 1
    fi
    read_cache
    read_ignored

    # Safety net: don't let the apply leave zero hosts. The session
    # ends when its last tab closes, taking every window with it. If
    # the user really wants a clean slate, --rebuild does it explicitly.
    # With a session, count its tabs: a cached host can have none.
    local final_count=$(( ${#ips[@]} - ${#_to_remove[@]} + ${#_to_add[@]} ))
    if session_exists; then
        local -A live=()
        local _p _t ip
        while IFS=$'\t' read -r _p _t ip; do live["$ip"]=1; done < <(host_tabs)
        final_count=$(( ${#live[@]} + ${#_to_add[@]} + ${#_to_reopen[@]} ))
        for ip in "${_to_remove[@]}"; do
            [[ -n "${live[$ip]:-}" ]] && final_count=$(( final_count - 1 ))
        done
    fi
    if (( final_count <= 0 )); then
        echo "Refusing: would leave zero hosts (session would self-destruct)." >&2
        echo "Use 'sshl --rebuild' if you really want to start over." >&2
        unlock_cache
        sleep 2.5
        return 0
    fi

    local ip c

    # Mutate in-memory state to the target shape (cache mirror, no
    # live session changes yet).
    for ip in "${_to_remove[@]}"; do
        local -a new_ips=()
        for c in "${ips[@]}"; do [[ "$c" != "$ip" ]] && new_ips+=("$c"); done
        ips=("${new_ips[@]}")
        ignored_ips+=("$ip")
        # shellcheck disable=SC2034 # write_ignored reads it
        ignored_name["$ip"]="${cached_name[$ip]:-${discovered_name[$ip]:-}}"
        unset 'cached_name[$ip]'
    done
    for ip in "${_to_add[@]}"; do
        ips+=("$ip")
        cached_name["$ip"]="${discovered_name[$ip]:-}"
    done

    # Persist before touching the live session. A failure here leaves
    # the session unchanged, so the user can retry without rebuilding.
    if ! write_cache; then
        unlock_cache
        echo "Error: failed to write $CACHE_FILE. Live session unchanged." >&2
        return 1
    fi
    if ! write_ignored; then
        unlock_cache
        echo "Error: failed to write $IGNORED_FILE. Cache updated, live session unchanged." >&2
        echo "Run 'sshl --rebuild' to restore a consistent state." >&2
        return 1
    fi
    unlock_cache

    # Live session changes. Failures are recoverable via 'sshl --rebuild'
    # since the cache is now authoritative.
    local has_session=0
    local -a no_tab=()
    session_exists && has_session=1
    local -a kept=()
    if (( has_session )); then
        mkdir -p "$TABS_DIR"
        # Open before closing, and close the tab running this list last:
        # the session ends with its last tab, and this script with its own.
        for ip in "${_to_add[@]}" "${_to_reopen[@]}"; do
            add_host_tab "$ip" || no_tab+=("$ip")
        done
        local own_tab="" own_ip=""
        [[ -n "${ZELLIJ_PANE_ID:-}" ]] && own_tab="$(pane_tab_id "$ZELLIJ_PANE_ID")"
        local -a order=()
        for ip in "${_to_remove[@]}"; do
            if [[ -n "$own_tab" && "$(tab_id_for_ip "$ip")" == "$own_tab" ]]; then own_ip="$ip"; else order+=("$ip"); fi
        done
        [[ -n "$own_ip" ]] && order+=("$own_ip")
        for ip in "${order[@]}"; do
            if [[ -z "$(host_tabs | awk -F'\t' -v ip="$ip" '$3 != ip')" ]]; then
                kept+=("$ip")
                continue
            fi
            close_host_tab "$ip"
        done
    fi

    echo "Added ${#_to_add[@]}, removed ${#_to_remove[@]}." >&2
    if (( has_session && ${#_to_reopen[@]} > 0 )); then
        echo "Opened ${#_to_reopen[@]} tab(s) again." >&2
    fi
    if (( ${#kept[@]} > 0 )); then
        echo "Kept the tab of $(format_host_list "${kept[@]}"), because closing it would end the session." >&2
    fi
    if (( ${#no_tab[@]} > 0 )); then
        echo "No tab for ${#no_tab[@]} host(s): $(format_host_list "${no_tab[@]}")." >&2
        echo "They are saved in the cache. Fix the cause above and run 'sshl --rebuild' to retry." >&2
    fi
    # Brief pause so the message is visible before the popup closes.
    if (( has_session )); then
        if (( ${#no_tab[@]} + ${#kept[@]} > 0 )); then sleep 2.5; else sleep 1.2; fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [[ "${1:-}" == "--all" ]]; then bootstrap_scan; else popup_scan; fi
fi
