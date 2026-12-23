#!/usr/bin/env bash
# sshl-updates.sh <user@ip> <name>: puts the number of pending package updates
# in the line above a host's shell. Logs in to count them once a day at most.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

file="$STATE_DIR/updates/${1#*@}"
mkdir -p "${file%/*}"

show() {
    local count title="$2"
    count="$(cat "$file" 2>/dev/null)"
    [[ "$count" =~ ^[0-9]+$ ]] || return
    title+=" · $count update"
    (( count == 1 )) || title+=s
    # A host without tmux shows its warning there instead.
    kitten @ set-window-title --match "id:$KITTY_WINDOW_ID and not title:^NO.TMUX" "$title" >/dev/null 2>&1
}

show "$@"
[[ -z "$(find "$file" -mmin -1440 2>/dev/null)" ]] || exit 0
# After a quick reconnect the check of the pane's last login can still be busy.
exec 5<>"$file.lock"
flock -n 5 || exit 0

# apt lists only what its last refresh saw, so that runs first where it can.
# The marker keeps a login banner from being read as the count.
remote='
if command -v apt; then
    if [ "$(id -u)" = 0 ]; then apt-get update -qq; else sudo -n apt-get update -qq; fi
    n=$(apt list --upgradable | tail -n +2 | wc -l)
elif command -v checkupdates; then n=$(checkupdates | wc -l)
elif command -v pacman; then n=$(pacman -Qu | wc -l)
elif command -v dnf; then n=$(dnf -q check-update | awk "NF && !/^(Last|Loaded|Obsoleting)/" | wc -l)
fi >/dev/null 2>&1
echo "SSHL_UPDATES=${n:-?}"'

# A failure counts as the attempt of the day, so that a refused login is not repeated.
if ! out="$("${SSH_BATCH[@]}" "$1" "$(for_any_shell "$remote")" 2>/dev/null)"; then
    touch "$file"
    exit
fi
sed -n 's/^SSHL_UPDATES=\([0-9]*\).*/\1/p' <<< "$out" > "$file"
show "$@"
