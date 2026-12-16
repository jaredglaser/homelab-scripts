#!/usr/bin/env bash
# Prints one line of facts about a host for the sshl status bar, such as
# "pve1 · up 3d14h · updates 7 · 12m".
#
#   host-info.sh [-f] --tab <ip>   a host tab's status bar
#   host-info.sh [-f] --pane       the host of the tab holding this pane (Ctrl+b r)
#   host-info.sh [-f] <user> <ip>
#   host-info.sh --hosts <session>   "3 hosts", for the status bar
#   host-info.sh --health <session>  "dead 0 · clients 1", for the status bar
#
# Returns at once with cached facts. When they are older than a day (or five
# minutes after a failed fetch), one login fetches new ones in the background.
# -f fetches now whatever the age.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

force=false
if [[ "${1:-}" == "-f" ]]; then
    force=true
    shift
fi

# Every tab's bar asks for these every few seconds. One caller at a time
# counts, at most every 4 seconds, and the rest read its answer: each count
# is a Zellij CLI call, and 20 tabs asking for their own would load the server.
if [[ "${1:-}" == "--hosts" || "${1:-}" == "--health" ]]; then
    session_name="${2:-}"
    valid_name "$session_name" && mkdir -p "$STATE_DIR" 2>/dev/null || exit 0
    stats="$STATE_DIR/bar-stats-$session_name"
    if [[ ! -f "$stats" ]] || (( $(date +%s) - $(stat -c %Y "$stats" 2>/dev/null || echo 0) >= 4 )); then
        (
            flock -n 8 || exit 0
            hosts=$(host_tabs | cut -f3 | sort -u | grep -c . || true)
            dead=$({ zj action list-panes --all --json 2>/dev/null || true; } | grep -c '"exited": true' || true)
            clients=$({ zj action list-clients 2>/dev/null || true; } | tail -n +2 | grep -c . || true)
            printf '%s\t%s\t%s\n' "$hosts" "$dead" "$clients" > "$stats.tmp.$$" && mv "$stats.tmp.$$" "$stats"
        ) 8>"$stats.lock"
    fi
    IFS=$'\t' read -r hosts dead clients < "$stats" 2>/dev/null || exit 0
    if [[ "$1" == "--health" ]]; then
        echo "dead $dead · clients $clients"
    elif (( hosts == 1 )); then
        echo "1 host"
    else
        echo "$hosts hosts"
    fi
    exit 0
fi

user="" ip="" name="" in_bar=false
# Only the bar reads colour markup. The Ctrl+b r pane prints plain text.
[[ "${1:-}" == "--tab" ]] && in_bar=true
if [[ "${1:-}" == "--pane" ]]; then
    session_name="${ZELLIJ_SESSION_NAME:-}"
    valid_name "$session_name" && [[ "${ZELLIJ_PANE_ID:-}" =~ ^[0-9]+$ ]] || exit 0
    tab="$(pane_tab_id "$ZELLIJ_PANE_ID")"
    [[ -n "$tab" ]] || exit 0
    ip="$(host_tabs | awk -F'\t' -v t="$tab" '!f && $2 == t {print $3; f = 1}')"
    set -- --tab "$ip"
fi
if [[ "${1:-}" == "--tab" ]]; then
    ip="${2:-}"
    # A tab that is not a host's has nothing to show.
    valid_ip "$ip" && [[ -f "$TABS_DIR/$ip/host" ]] || exit 0
    IFS=$'\t' read -r _ user name < "$TABS_DIR/$ip/host" || true
else
    user="${1:-}"
    ip="${2:-}"
fi

valid_ip "$ip" && valid_user "$user" || exit 0
valid_name "${name:-}" || name="$ip"
shown="$name"
# The bar draws the name in its accent colour, as the tmux version did.
$in_bar && shown="#[bg=$BAR_MID,fg=$BAR_ACCENT]$name#[bg=$BAR_MID,fg=$BAR_TEXT]"

if ! command -v flock &>/dev/null; then
    echo "host-info: needs flock. Install util-linux."
    exit 0
fi

cache_dir="$STATE_DIR/host-info"
if ! mkdir -p "$cache_dir" 2>/dev/null || [[ ! -w "$cache_dir" ]]; then
    echo "host-info: cannot write to $cache_dir. Check its permissions."
    exit 0
fi
cache="$cache_dir/$ip"
lock="$cache.lock"
ttl=86400
retry_ttl=300

format_age() {
    local s=$1
    if   (( s < 60 ));    then printf '< 1m'
    elif (( s < 3600 ));  then printf '%dm' "$((s/60))"
    elif (( s < 86400 )); then printf '%dh' "$((s/3600))"
    else                       printf '%dd' "$((s/86400))"
    fi
}

format_uptime() {
    local s=$1
    local d=$((s/86400))
    local h=$(((s%86400)/3600))
    local m=$(((s%3600)/60))
    if   (( d > 0 )); then printf '%dd%dh' "$d" "$h"
    elif (( h > 0 )); then printf '%dh%dm' "$h" "$m"
    else                   printf '%dm' "$m"
    fi
}

# 0 when the cache is young enough to skip a fetch. A failed fetch ("?")
# is retried after five minutes instead of a day.
cache_is_fresh() {
    [[ -f "$cache" ]] || return 1
    local mtime up=""
    mtime=$(stat -c %Y "$cache" 2>/dev/null || echo 0)
    IFS=$'\t' read -r up _ < "$cache" 2>/dev/null || true
    local limit=$ttl
    [[ "$up" == "?" ]] && limit=$retry_ttl
    (( $(date +%s) - mtime < limit ))
}

remote=$(cat <<'REMOTE'
up_sec=$(awk '{print int($1)}' /proc/uptime 2>/dev/null)
[ -z "$up_sec" ] && up_sec="?"

# Root runs apt-get update directly. Non-root tries passwordless sudo and
# falls through silently when it can't.
sync_apt() {
    if [ "$(id -u)" = "0" ]; then
        apt-get update -qq >/dev/null 2>&1 || true
    elif command -v sudo >/dev/null 2>&1; then
        sudo -n apt-get update -qq >/dev/null 2>&1 || true
    fi
}

if command -v apt >/dev/null 2>&1; then
    sync_apt
    n=$(apt list --upgradable 2>/dev/null | tail -n +2 | wc -l)
elif command -v checkupdates >/dev/null 2>&1; then
    n=$(checkupdates 2>/dev/null | wc -l)
elif command -v pacman >/dev/null 2>&1; then
    n=$(pacman -Qu 2>/dev/null | wc -l)
elif command -v dnf >/dev/null 2>&1; then
    n=$(dnf -q check-update 2>/dev/null | awk 'NF && !/^(Last|Loaded|Obsoleting)/' | wc -l)
else
    n="?"
fi

printf 'SSHL_INFO\t%s\t%s\n' "$up_sec" "$n"
REMOTE
)

# One login per host at a time, however many tabs or windows ask. A
# background fetch gives way to one already running, and -f waits its turn.
fetch_facts() {
    exec 7>"$lock"
    if $force; then
        flock -w 130 7 || return 0
    else
        flock -n 7 || return 0
        cache_is_fresh && return 0
    fi
    # The overall limit frees the lock when a host stops answering mid-fetch.
    out=$(timeout 120 ssh "${SSH_BATCH_OPTS[@]}" "$user@$ip" "$remote" 2>/dev/null) || out=""
    line="$(printf '%s\n' "$out" | sed -n 's/^SSHL_INFO\t//p' | head -n1)"
    [[ "$line" =~ ^([0-9]+|\?)$'\t'([0-9]+|\?)$ ]] || line=$'?\t?'
    tmp="$cache.tmp.$$"
    if ! { printf '%s\n' "$line" > "$tmp" && mv "$tmp" "$cache"; }; then rm -f "$tmp"; fi
}

# Refresh facts runs in a pane that closes when this script exits, and
# Zellij kills whatever that pane started, so -f waits for its fetch.
if $force; then
    ( fetch_facts ) </dev/null >/dev/null 2>&1
elif ! cache_is_fresh; then
    ( fetch_facts ) </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null || true
fi

up_at_fetch="?" updates="?"
if [[ -f "$cache" ]]; then
    IFS=$'\t' read -r up_at_fetch updates < "$cache" || true
fi

if [[ ! "$up_at_fetch" =~ ^[0-9]+$ ]]; then
    echo "$shown: no facts yet. Retrying in 5 minutes, or right-click its pane for Refresh facts."
    exit 0
fi

mtime=$(stat -c %Y "$cache" 2>/dev/null || date +%s)
age=$(( $(date +%s) - mtime ))
printf '%s · up %s · updates %s · %s\n' "$shown" "$(format_uptime $((up_at_fetch + age)))" "$updates" "$(format_age "$age")"
