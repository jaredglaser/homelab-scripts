#!/usr/bin/env bash
# The strip at the bottom of the window. A click on an entry runs the action
# from kitty.conf that its key runs. It reads the mouse itself, because kitty
# drops a click on a link when the button is down for half a second or more.
prefix="Ctrl+Shift+"
entries=("K all keys" "J jump to host" "S scan for hosts" "I ignored hosts" "R reconnect")

draw() {
    printf '\033[?25l\033[?7l\033[H\033[2J\033]22;pointer\033\\\033[38;5;245m%s\033[0m' "$prefix"
    printf '  \033[38;5;208m%s\033[0m' "${entries[@]/ /$'\033[0m' }"
    printf '\033[?1000;1006h'
}

click() {
    local entry action left=$(( ${#prefix} + 2 ))
    for entry in "${entries[@]}"; do
        if (( $1 > left && $1 <= left + ${#entry} )); then
            action="${entry#* }"
            kitten @ action "${action// /_}" >/dev/null 2>&1
            return
        fi
        (( left += ${#entry} + 2 ))
    done
}

stty -echo -icanon
# kitty reports the size at once and after every change, as ESC [ 48 ; ... t.
# A press of the left button arrives as ESC [ < 0 ; column ; row M.
printf '\033[?2048h'
event=""
while read -rsN1 char; do
    event+="$char"
    [[ "$char" == [a-zA-Z] ]] || continue
    case "$event" in
        *'[48;'*t) draw ;;
        *'[<0;'*M) event="${event##*'<0;'}"; click "${event%%;*}" ;;
    esac
    event=""
done
