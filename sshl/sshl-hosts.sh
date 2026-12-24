#!/usr/bin/env bash
# The host lists. "first" runs in the terminal that started sshl, before there
# is a window. "scan" and "ignored" run in a tab of their own in it.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

# The tab closes with this script, so a message has to be waited for. Not with
# the lock held: kitty needs it to save the tab order.
[[ "$1" == first ]] || trap '(( $? == 0 )) || { unlock_hosts; read -rsp "Press Enter to close."; }' EXIT

# A second click or key press brings up the list that is already open.
if [[ "$1" != first ]] && exec 5>"$STATE_DIR/$1.lock" && ! flock -n 5; then
    kitten @ focus-tab --match "cmdline:sshl-hosts.sh and cmdline:^$1\$ and not window_id:$KITTY_WINDOW_ID" 2>/dev/null
    exit 0
fi

load_config
read_hosts
require fzf

# choose <ticked> <header>: a list of the "<ip><TAB><text>" lines in rows, the
# first <ticked> of them ticked. Sets ticked to the ticked addresses. Ends the
# script when it is cancelled, or with fzf's message when fzf cannot show it.
choose() {
    local ticks="" out rc i
    for (( i = 1; i <= $1; i++ )); do ticks+="pos($i)+select+"; done
    # fzf gives the highlighted line when nothing is ticked. A search that
    # matches nothing hides every line, and then it gives only the ticked ones.
    # Keys typed ahead must not filter the list before every tick is set.
    out="$(fzf --disabled --multi --reverse --no-sort --delimiter='\t' --with-nth=2 \
        --header="$(fold -s -w "$(( $(tput cols) - 4 ))" <<< "$2")" \
        --bind="start:unbind(zero),load:${ticks}first+enable-search" \
        --bind='enter:rebind(zero)+change-query(no/such/host)' --bind='zero:accept' \
        --bind='double-click:ignore' <<< "${rows%$'\n'}")"
    rc=$?
    (( rc != 130 )) || exit 0
    (( rc <= 1 )) || exit "$rc"
    mapfile -t ticked < <(cut -f1 <<< "$out" | grep .)
}

row() {
    printf '%s\t%-15s  %s%s\n' "$1" "$1" "$(name_of "$1")" "${2:-}"
}

scan() {
    local ip name
    require nmap
    echo "Scanning $subnet for hosts..." >&2
    mapfile -t found < <(
        nmap -n -Pn -p 22 --open --min-parallelism 32 --max-rtt-timeout 50ms --max-retries 1 -oG - -- "$subnet" \
            | awk '/22\/open/ { print $2; print "  " $2 > "/dev/stderr" }' | sort -V
    )
    wait $! || die "Error: nmap could not scan $subnet. Its message is above."

    while IFS=$'\t' read -r ip name; do
        if valid_name "$name"; then saved_name["$ip"]="$name"; fi
    done < <(for ip in "${found[@]}"; do
        [[ -n "${host_name[$ip]:-}${saved_name[$ip]:-}" ]] || printf '%s\t%s\n' "$ip" "$(remote_name "$ip")" &
    done; wait)
}

# The marks keep a login banner, and a name of several lines, from being read as the name.
remote_name() {
    local name target="${host_user[$1]:-$default_user}@$1" batch=("${SSH_BATCH[@]}")
    # A new host's key is accepted, unless your ssh config has a rule of its own.
    ! ssh -G "$target" | grep -qx 'stricthostkeychecking ask' || batch+=(-o StrictHostKeyChecking=accept-new)
    # One line at most, because every line that comes out of here names a host.
    name="$("${batch[@]}" "$target" "$(for_any_shell 'echo "SSHL_NAME=$(hostname -s)="')" 2>/dev/null | sed -n 's/^SSHL_NAME=\(.*\)=$/\1/p' | head -n 1 | cut -c 1-64)"
    [[ -n "$name" ]] || name="$(getent hosts "$1" | awk '{ sub(/\..*/, "", $2); print $2; exit }')"
    printf '%s' "$name"
}

open_tab() {
    local window
    # shellcheck disable=SC2046  # two lists of words
    window="$(kitten @ launch --type=tab --keep-focus --tab-title "$(name_of "$1")" --title "$(name_of "$1")" $(pane_args shell "$1"))" &&
        kitten @ launch --match "window_id:$window" --keep-focus $(pane_args command "$1") >/dev/null
}

pick_hosts() {
    local ip rows="" header="Ticked hosts get a tab. Tab or right-click ticks a host, Enter applies, Esc cancels."
    local -a new=() was_ticked=("${ips[@]}") dropped=() kept=()
    scan
    for ip in "${found[@]}"; do
        in_list "$ip" "${ips[@]}" "${ignored_ips[@]}" || new+=("$ip")
    done

    if [[ "$1" == first ]]; then
        (( ${#found[@]} > 0 )) || die "No hosts answered on port 22 in $subnet. Check the subnet= line in $CONFIG_FILE."
        was_ticked=("${new[@]}")
        for ip in "${new[@]}"; do rows+="$(row "$ip")"$'\n'; done
        for ip in "${found[@]}"; do
            in_list "$ip" "${new[@]}" || rows+="$(row "$ip" "  (ignored)")"$'\n'
        done
    else
        (( ${#new[@]} > 0 )) || header="Scan of $subnet found no new hosts."$'\n'"$header"
        for ip in "${ips[@]}"; do rows+="$(row "$ip")"$'\n'; done
        for ip in "${new[@]}"; do rows+="$(row "$ip" "  (new)")"$'\n'; done
    fi

    choose "${#was_ticked[@]}" "$header"
    (( ${#ticked[@]} > 0 )) || die "At least one host needs a tab, so nothing was changed."
    for ip in "${was_ticked[@]}"; do
        in_list "$ip" "${ticked[@]}" || dropped+=("$ip")
    done

    # Read again under the lock, so that a tab dragged while the list was open
    # keeps its new place.
    local -A names=()
    for ip in "${!saved_name[@]}"; do names["$ip"]="${saved_name[$ip]}"; done
    lock_hosts
    read_hosts
    for ip in "${!names[@]}"; do saved_name["$ip"]="${names[$ip]}"; done
    for ip in "${ips[@]}"; do in_list "$ip" "${dropped[@]}" || kept+=("$ip"); done
    for ip in "${ticked[@]}"; do in_list "$ip" "${kept[@]}" || kept+=("$ip"); done
    ips=("${kept[@]}") kept=()
    for ip in "${ignored_ips[@]}" "${dropped[@]}"; do
        in_list "$ip" "${ips[@]}" "${kept[@]}" || kept+=("$ip")
    done
    ignored_ips=("${kept[@]}")
    save_hosts
    unlock_hosts
    [[ "$1" != first ]] || return 0

    local close="" failed=0
    for ip in "${ticked[@]}"; do
        kitten @ ls --match "$(host_match "$ip")" >/dev/null 2>&1 || open_tab "$ip" || failed=1
    done
    for ip in "${dropped[@]}"; do close+="${close:+ or }$(host_match "$ip")"; done
    [[ -z "$close" ]] || kitten @ close-tab --ignore-no-match --match "$close" || failed=1
    exit "$failed"
}

pick_ignored() {
    local ip rows=""
    local -a kept=()
    (( ${#ignored_ips[@]} > 0 )) || die "No ignored hosts."
    for ip in "${ignored_ips[@]}"; do rows+="$(row "$ip")"$'\n'; done
    choose 0 "Tick a host to offer it again in the next scan. Tab or right-click ticks, Enter applies, Esc cancels."
    lock_hosts
    read_hosts
    for ip in "${ignored_ips[@]}"; do in_list "$ip" "${ticked[@]}" || kept+=("$ip"); done
    ignored_ips=("${kept[@]}")
    save_hosts
}

case "$1" in
    ignored) pick_ignored ;;
    *)       pick_hosts "$1" ;;
esac
