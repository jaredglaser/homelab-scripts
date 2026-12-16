#!/usr/bin/env bash
# Started by sshl, one per session, and ends with it. Saves the tab order to
# ips.cache each time a tab moves, and shows a notice when a host's pane exits.
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

session_name="${1:?usage: sshl-watch.sh <session>}"
poll="${SSHL_WATCH_POLL_OVERRIDE:-10}"
mkdir -p "$STATE_DIR" || exit 1

exec 8>"$STATE_DIR/watch-$session_name.lock"
flock -n 8 || exit 0

exec 3< <(exec zellij --session "$session_name" events --type tab_moved pane_exited --no-initial-state 2>/dev/null 8>&-)
events_pid=$!
trap 'kill "$events_pid" 2>/dev/null' EXIT

declare -A last_notice=()

# A host drop exits both of its panes, so one notice per tab covers both.
notify_drop() {
    local pane="$1" line tab ip name
    [[ "$pane" =~ ^[0-9]+$ ]] || return 0
    line="$(terminal_panes | awk -F'\t' -v want="$pane" '!f && $1 == want && $5 != "-" {print; f = 1}')"
    [[ -n "$line" ]] || return 0
    IFS=$'\t' read -r _ tab _ _ ip name <<<"$line"
    if [[ -n "${last_notice[$tab]:-}" ]] && (( SECONDS - last_notice[$tab] < 10 )); then
        return 0
    fi
    last_notice[$tab]=$SECONDS
    [[ "$name" == "-" ]] && name="$ip"
    ZELLIJ_SESSION_NAME="$session_name" ZELLIJ_PANE_ID="$pane" \
        sshl_prompt notify "$name dropped. Press Enter in its pane to reconnect." \
        --at bottom-right --no-pane-name --no-tab-name --timeout 10s >/dev/null 2>&1 || true
}

# zellij events waits forever when the session ends while it is still
# connecting, so the session is also checked between events.
while :; do
    if IFS= read -r -t "$poll" -u 3 event; then
        case "$event" in
            *'"event":"tab_moved"'*) save_order_from_session ;;
            *'"event":"pane_exited"'*)
                [[ "$event" =~ \"pane_id\":\"terminal_([0-9]+)\" ]] || continue
                notify_drop "${BASH_REMATCH[1]}"
                ;;
        esac
    elif (( $? > 128 )); then
        session_exists || break
    else
        break
    fi
done
