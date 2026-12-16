#!/usr/bin/env bash
# The second row of a host tab's bar: the host's facts, the session's health
# and a menu button. A click on the button opens the right-click menu of the
# pane you were in, so Refresh facts and the rest need no right button.
#
#   bar-row.sh <ip>
#
# This row is a terminal pane, not zjstatus, because zjstatus cannot run
# anything on a click. It is one pane, not zjstatus beside a button, because
# Zellij draws border lines around panes placed side by side here, and one of
# them covers the bar's first row.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

ip="${1:-}"
session_name="${ZELLIJ_SESSION_NAME:-}"
valid_ip "$ip" && valid_name "$session_name" && [[ "${ZELLIJ_PANE_ID:-}" =~ ^[0-9]+$ ]] || exit 0

BUTTON=" ☰ menu "
BUTTON_WIDTH=8
facts="" health=""

draw() {
    local cols plain right_width left_room
    cols=$(tput cols 2>/dev/null || echo 80)
    plain=$(printf '%s' "$facts" | sed 's/\x1b\[[0-9;]*m//g')
    right_width=$(( ${#health} + 2 + BUTTON_WIDTH ))
    left_room=$(( cols - right_width - 2 ))
    # A name too long for the row loses its colour with its end.
    if (( ${#plain} > left_room )); then
        facts="${plain:0:$(( left_room > 1 ? left_room - 1 : 0 ))}…"
        plain="$facts"
    fi
    printf '\033[H%s%s\033[2K  %s%*s%s  %s%s%s\033[0m' \
        "$(ansi_bg "$BAR_MID")" "$(ansi_fg "$BAR_TEXT")" "$facts" \
        $(( left_room > ${#plain} ? left_room - ${#plain} : 0 )) "" "$health" \
        "$(ansi_bg "$BAR_DARK")$(ansi_fg "$BAR_ACCENT")" "$BUTTON" "$(ansi_bg "$BAR_MID")"
}

refresh() {
    facts=$("$INFO_SCRIPT" --tab "$ip" 2>/dev/null | head -n1)
    health=$("$INFO_SCRIPT" --health "$session_name" 2>/dev/null | head -n1)
    draw
}

# A click or a focus key can land focus here. Hand it back, so typing goes
# where it did and the menu opens for the pane you were in, its host items
# acting on this tab.
give_back_focus() {
    if { zj action list-panes --json 2>/dev/null || true; } | awk -v me="$ZELLIJ_PANE_ID" '
        /"id":/ { id = $0; gsub(/[^0-9]/, "", id) }
        /"is_plugin": true/ { id = "" }
        /"is_focused": true/ && id == me { found = 1 }
        END { exit !found }'; then
        zj action focus-last-pane 2>/dev/null || true
    fi
}

trap 'printf "\033[?1000l\033[?1006l\033[?1004l\033[?7h\033[?25h"' EXIT
trap draw WINCH
stty -echo -icanon 2>/dev/null || true
# Autowrap off: a row that fills the last column would wrap, scroll this
# one-line pane and leave it showing nothing but the last cell.
printf '\033[?25l\033[?7l\033[?1000h\033[?1006h\033[?1004h'
refresh

# Mouse reports arrive as ESC [ < button ; column ; row M (press) or m
# (release), and gaining focus as ESC [ I.
seq="" next=$(( SECONDS + 5 ))
while :; do
    if IFS= read -r -s -n1 -d '' -t 1 c; then
        case "$seq$c" in
            $'\033'|$'\033['|$'\033[<'|$'\033[<'*[0-9\;]) seq+="$c"; continue ;;
            $'\033[<'*[Mm])
                IFS=';' read -r button col _ <<< "${seq#$'\033[<'}"
                seq=""
                [[ "$c" == M && "$button" == 0 ]] || continue
                give_back_focus
                (( col > $(tput cols 2>/dev/null || echo 80) - BUTTON_WIDTH )) && zj action open-context-menu 2>/dev/null
                ;;
            $'\033[I') seq=""; give_back_focus ;;
            $'\033[O') seq="" ;;
            *) seq=""; give_back_focus ;;
        esac
    elif (( $? <= 128 )); then
        break
    fi
    if (( SECONDS >= next )); then
        refresh
        next=$(( SECONDS + 5 ))
    fi
done
