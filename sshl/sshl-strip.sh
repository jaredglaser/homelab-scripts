#!/usr/bin/env bash
# The strip at the bottom of the window. Each entry is a link that
# kitty/open-actions.conf turns into the same action as its key.
entry() {
    printf '  \033]8;;sshl:%s\033\\\033[38;5;208m%s\033[0m %s\033]8;;\033\\' "$1" "$2" "$3"
}

draw() {
    printf '\033[?25l\033[?7l\033[H\033[2J\033[38;5;245mCtrl+Shift+\033[0m'
    entry all_keys K "all keys"
    entry jump_to_host J "jump to host"
    entry scan_for_hosts S "scan for hosts"
    entry ignored_hosts I "ignored hosts"
    entry reconnect R "reconnect"
}

stty -echo
trap draw WINCH
draw
sleep infinity &
while :; do wait; done
