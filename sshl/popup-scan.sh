#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"
load_config

# Run nmap, present a multi-select fzf where each row carries an
# explicit action tag: CURRENT (already a tab) or NEW (just found).
# Ticking acts on the row in the obvious way:
#   tick CURRENT → close its tab + add to ignored
#   tick NEW     → add a tab + cache it
#   untouched    → no-op
#
# This avoids relying on fzf's preselect (which is unreliable across
# many entries and can silently leave the diff thinking "nothing was
# kept", closing every tab and ending the session).
popup_scan() {
    require fzf
    require nmap
    read_cache
    read_ignored
    scan_subnet

    local -A in_cache=()
    local -A in_ignored=()
    local ip
    for ip in "${ips[@]}";         do in_cache["$ip"]=1; done
    for ip in "${ignored_ips[@]}"; do in_ignored["$ip"]=1; done

    # Combined list: cache order first, then discovered newcomers.
    local -a entries=()
    local -A entry_tag=()
    for ip in "${ips[@]}"; do
        entries+=("$ip"); entry_tag["$ip"]="CURRENT"
    done
    for ip in "${discovered_ips[@]}"; do
        [[ -n "${in_cache[$ip]:-}" ]]   && continue
        [[ -n "${in_ignored[$ip]:-}" ]] && continue
        entries+=("$ip"); entry_tag["$ip"]="NEW"
    done

    if [[ ${#entries[@]} -eq 0 ]]; then
        echo "Nothing to show: no cached hosts, no scan results, all results ignored." >&2
        return 0
    fi

    # Padded tag so columns align and awk still sees one token per
    # field (whitespace-separated).
    local fzf_input="" name display_name tag
    for ip in "${entries[@]}"; do
        name="${cached_name[$ip]:-${discovered_name[$ip]:-}}"
        display_name="${name:--}"
        tag="${entry_tag[$ip]}"
        printf -v fzf_input '%s%-7s  %-15s  %s\n' "$fzf_input" "$tag" "$ip" "$display_name"
    done
    fzf_input="${fzf_input%$'\n'}"

    local header
    header=$'space toggle • tab toggle+down • enter apply • esc cancel\n'
    header+='tick CURRENT to remove (and ignore)  •  tick NEW to add  •  leave alone for no change'

    # Preview pane: live host-info for the highlighted IP. {2} is the
    # IP column. Errors absorbed so a slow host doesn't blank fzf.
    local preview_cmd
    preview_cmd="'$INFO_SCRIPT' '$default_user' {2} 2>&1 || true"

    # fzf --multi falls back to the focused line when Enter is pressed
    # with nothing marked, which silently ticks the first row. Every
    # selection-changing keybind touches a flag file. Enter only accepts
    # when the flag exists, otherwise it aborts to a no-op. (transform
    # action requires fzf 0.45+.)
    local flag
    flag=$(mktemp)
    rm -f "$flag"
    # Global, so the signal traps can still name it after the function returns.
    _scan_flag="$flag"
    trap 'rm -f "$_scan_flag"' RETURN EXIT
    trap 'rm -f "$_scan_flag"; exit 130' INT TERM HUP

    local result
    result=$(printf '%s\n' "$fzf_input" \
        | SSHL_FLAG="$flag" fzf --multi --reverse --no-sort --height=100% \
              --header="$header" --header-first \
              --preview="$preview_cmd" --preview-window=right:45%:wrap \
              --bind='space:execute-silent(touch "$SSHL_FLAG")+toggle+down' \
              --bind='tab:execute-silent(touch "$SSHL_FLAG")+toggle+down' \
              --bind='btab:execute-silent(touch "$SSHL_FLAG")+toggle+up' \
              --bind='enter:transform([ -e "$SSHL_FLAG" ] && echo accept || echo abort)' \
              --prompt='hosts> ') || {
        echo "No changes." >&2
        return 0
    }

    [[ -z "$result" ]] && { echo "No changes." >&2; return 0; }

    local -a to_add=() to_remove=()
    local stag sip line
    while IFS= read -r line; do
        stag=$(awk '{print $1}' <<<"$line")
        sip=$(awk '{print $2}' <<<"$line")
        [[ -z "$sip" ]] && continue
        case "$stag" in
            CURRENT) to_remove+=("$sip") ;;
            NEW)     to_add+=("$sip") ;;
        esac
    done <<<"$result"

    apply_scan_diff to_add to_remove
}

apply_scan_diff() {
    local -n _to_add=$1
    local -n _to_remove=$2

    if (( ${#_to_add[@]} == 0 && ${#_to_remove[@]} == 0 )); then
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
    local final_count=$(( ${#ips[@]} - ${#_to_remove[@]} + ${#_to_add[@]} ))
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
    if (( has_session )); then
        mkdir -p "$TABS_DIR"
        for ip in "${_to_remove[@]}"; do
            close_host_tab "$ip"
        done
        for ip in "${_to_add[@]}"; do
            add_host_tab "$ip" || no_tab+=("$ip")
        done
    fi

    echo "Added ${#_to_add[@]}, removed ${#_to_remove[@]}." >&2
    if (( ${#no_tab[@]} > 0 )); then
        echo "No tab for ${#no_tab[@]} host(s): $(format_host_list "${no_tab[@]}")." >&2
        echo "They are saved in the cache. Fix the cause above and run 'sshl --rebuild' to retry." >&2
    fi
    # Brief pause so the message is visible before the popup closes.
    if (( has_session )); then
        if (( ${#no_tab[@]} > 0 )); then sleep 2.5; else sleep 1.2; fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then popup_scan; fi
