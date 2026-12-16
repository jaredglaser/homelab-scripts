#!/usr/bin/env bash
# Saves the tab order to ips.cache each time a tab moves. Started by sshl,
# one per session. It ends when the session ends.
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

session_name="${1:?usage: sshl-watch.sh <session>}"
poll="${SSHL_WATCH_POLL_OVERRIDE:-10}"
mkdir -p "$STATE_DIR" || exit 1

exec 8>"$STATE_DIR/watch-$session_name.lock"
flock -n 8 || exit 0

exec 3< <(exec zellij --session "$session_name" events --type tab_moved --no-initial-state 2>/dev/null 8>&-)
events_pid=$!
trap 'kill "$events_pid" 2>/dev/null' EXIT

# zellij events waits forever when the session ends while it is still
# connecting, so the session is also checked between events.
while :; do
    if IFS= read -r -t "$poll" -u 3 _; then
        save_order_from_session
    elif (( $? > 128 )); then
        session_exists || break
    else
        break
    fi
done
