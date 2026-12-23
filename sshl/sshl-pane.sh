#!/usr/bin/env bash
# Runs in both panes of a host's tab: "sshl-pane.sh shell <ip>" on the left and
# "sshl-pane.sh command <ip>" on the right. Connects, falls back, reconnects.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

pane="$1" ip="$2"

# Ctrl+Shift+R. It ends the pane's program, and the loop at the end starts it
# again. The hangup goes to everything the program started, and to this script.
restart() {
    restarting=true trapped=true
    kill -HUP 0
}
restarting=false
trap restart USR2
# A window that closes sends more than one hangup, and another one would cut the cleanup short.
trap '$restarting || { trap "" HUP TERM; exit; }' HUP
trap 'trap "" HUP TERM; exit' TERM

# sshl checked the config when it started, but it may have been edited since.
until ( load_config ); do read -rsp "Press Enter to try again." || exit; echo; done
load_config
read_hosts 2>/dev/null
name="$(name_of "$ip")"
target="${host_user[$ip]:-$default_user}@$ip"

fill() {
    local cmd="${1//\{ip\}/$ip}"
    cmd="${cmd//\{user\}/${target%@*}}"
    printf '%s' "${cmd//\{hostname\}/$name}"
}

# Ends a dead connection within 40 seconds. LocalCommand runs once the login
# has succeeded, which ssh's exit status cannot tell: it is 255 both for a
# refused login and for a lost connection.
ssh_opts=(-o LogLevel=ERROR -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3
          -o ControlPath=none -o RemoteCommand=none -o PermitLocalCommand=yes -o "LocalCommand=kill -USR1 $$")

# Runs on the host. $1 is a line to print first in a new tmux session.
# TERM is xterm-256color (kitty.conf), and every option here exists in tmux 3.1.
# It exits with 44 when the shell was closed. Any other status means that the
# script could not do its work, or did not even run.
remote='
t() { $limit tmux -u -L sshl "$@"; }
command -v tmux >/dev/null || exit 42
# A tmux server that hangs would hang the pane too. The second try is for the message.
limit="timeout --foreground 10"
$limit true 2>/dev/null || limit=
t has-session -t =main >/dev/null 2>&1
case $? in
0) ;;
124) limit="timeout -v --foreground 1"; t has-session; exit 43 ;;
*) t -f /dev/null start-server \; source-file - \; new-session -d -s main \
    sh -c "[ -z \"\$1\" ] || echo \"\$1\"; exec env -u TMUX -u TMUX_PANE \"\${SHELL:-/bin/sh}\" -l" sh "$1" <<EOF || exit 43
set -g history-limit 50000
set -g status off
set -g prefix None
set -g mouse on
set -g set-clipboard on
set -g mode-keys emacs
set -g default-terminal screen-256color
set -s escape-time 10
unbind -n MouseDown3Pane
unbind -n M-MouseDown3Pane
unbind -a -T copy-mode
bind -T copy-mode Any send -X cancel
bind -T copy-mode WheelUpPane send -X -N 3 scroll-up
bind -T copy-mode WheelDownPane send -X -N 3 scroll-down
bind -T copy-mode MouseDown1Pane select-pane
bind -T copy-mode MouseDrag1Pane send -X begin-selection
bind -T copy-mode MouseDragEnd1Pane send -X copy-selection-and-cancel
EOF
;;
esac
limit=
t attach -t =main || { t has-session -t =main 2>/dev/null && exit 43; }
exit 44'

say() { printf '\n\033[33m%s\033[0m\n' "$(fold -s -w "$(tput cols)" <<< "$1")"; }

mark() {
    kitten @ "$1" --match "$2:$KITTY_WINDOW_ID" "${@:3}" >/dev/null 2>&1
}

on_connected() {
    trapped=true connected=true reached=true connected_at=$SECONDS
    [[ "$mode" == tmux ]] || return
    mark set-tab-title window_id "$name"
    mark set-tab-color window_id active_bg=NONE active_fg=NONE inactive_bg=NONE inactive_fg=NONE
    mark set-window-title id "$name"
    stop_updates
    # timeout gives it a process group of its own, so Ctrl+Shift+R leaves it alone.
    timeout 130 "$SSHL_DIR/sshl-updates.sh" "$target" "$name" </dev/null >/dev/null 2>&1 &
    updates_pid=$!
}

# Only while it is still a job of this script: its number may be another program's by now.
stop_updates() {
    # shellcheck disable=SC2046  # one number per word
    ! in_list "$updates_pid" $(jobs -p) || kill "$updates_pid" 2>/dev/null
}

# Runs a command with the pane's terminal as its input and sets rc. It runs in
# the background, because bash holds back a trap until a foreground command ends.
# The status comes through fd 9: when the command ends just as a trap runs,
# wait loses it, and a host without tmux would look like a shell that was closed.
exec 9<> <(:)
await() {
    { "$@" 9>&-; echo "$?" >&9; } <&0 &
    local child=$!   # a trap starts jobs too
    while trapped=false; wait "$child" 2>/dev/null; $trapped; do :; done
    read -rt 1 -u 9 rc || rc=129   # a hangup ended it
}

# wait_enter [seconds]
wait_enter() {
    $restarting && return
    await bash -c 'read -rs ${1:+-t "$1"}' _ "$@"
    stty sane
    (( rc != 1 )) || exit   # 1 is a closed window, more than 128 a timeout
}

run() {
    connected=false restarting=false
    await env --default-signal=INT,QUIT "$@"
    # A dropped connection leaves the terminal as the remote program set it:
    # raw, on the alternate screen, reporting the mouse.
    stty sane
    printf '\033[?1049l\033[?1000;1002;1003;1006;2004;1l\033[?25h\033[0m\r'
    ! $connected || (( SECONDS - connected_at < 60 )) || delay=5
}

# As run, for an automatic retry. ssh's own messages decide whether another try
# is allowed: only a known network failure is, so no refused login is repeated.
run_retry() {
    local log errors
    log="$(mktemp)" && exec 7>"$log" 8<"$log" && rm -f "$log"
    run "$@" 2>&7
    errors="$(cat <&8)"
    exec 7>&- 8<&-
    [[ -z "$errors" ]] || printf '%s\n' "$errors"
    $connected || network_failure "$errors" || reached=false
}

ended_text="The earlier shell on $name has ended, probably because the host restarted. This is a new one."
ended="" connected=false connected_at=0 drops=0 reached=false delay=5 updates_pid=""
trap on_connected USR1
trap trapped=true INT
# shellcheck disable=SC2046  # one number per word
trap 'kill $(jobs -p) 2>/dev/null' EXIT

if [[ "$pane" == shell ]]; then
    cmd="${host_left_cmd[$ip]:-$left_cmd}"
else
    cmd="${host_right_cmd[$ip]:-$right_cmd}"
fi
cmd="$(fill "$cmd")"
label="${cmd##* }"
[[ "$label" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || label="$cmd"
mode=custom
if [[ -z "$cmd" ]]; then
    mode=tmux
elif [[ "$pane" == command ]]; then
    printf '\033]2;%s\033\\' "$label"
    [[ "$cmd" != ssh\ * ]] || { mode="command"; cmd="ssh ${ssh_opts[*]@Q} ${cmd#ssh }"; }
fi

while :; do
    case "$mode" in
        tmux)  argv=(ssh "${ssh_opts[@]}" -t "$target" "$(for_any_shell "$remote" "$ended")") ;;
        plain) argv=(ssh "${ssh_opts[@]}" "$target") ;;
        *)     argv=(bash -c "$cmd") ;;
    esac
    if $reached; then run_retry "${argv[@]}"; else run "${argv[@]}"; fi

    # A router may close the connection instead of giving a status, when it is
    # asked to run something. Twice right after the login is taken for that.
    ! $connected || (( rc == 255 && SECONDS - connected_at < 3 && ++drops )) || drops=0

    if $restarting; then
        ! $connected || [[ "$mode" != tmux ]] || ended="$ended_text"
        delay=5
    elif [[ "$mode" == tmux ]] && $connected && (( drops > 1 || (rc < 128 && rc != 44) )); then
        mark set-tab-color window_id active_bg=#d7005f active_fg=white inactive_bg=#5f0030 inactive_fg=white
        mark set-window-title id "NO TMUX: closing or dropping ends this shell"
        if (( rc == 43 )); then
            say "tmux on $name did not start, so this is a plain shell. It ends if you close the window or the connection drops. The message from tmux is above."
        else
            say "tmux is not installed on $name, so this is a plain shell. It ends if you close the window or the connection drops. To protect it, install tmux on $name, then press Ctrl+Shift+R here."
        fi
        mode=plain ended="" drops=0
        continue
    elif [[ "$mode" == plain ]] && $connected && (( rc == 255 )); then
        mark set-tab-title window_id "$name (lost)"
        say "Lost the connection to $name. It has no tmux, so that shell and anything running in it has ended. Press Enter to open a new one."
        reached=false
        wait_enter
    elif [[ "$mode" == custom ]] || (( rc != 255 || drops > 1 )); then
        if [[ "$pane" == shell && "$mode" != custom ]]; then
            say "You closed the shell on $name. Press Enter to open a new one."
        else
            say "$label on $name has ended. Press Enter to run it again."
        fi
        ended="" reached=false drops=0
        wait_enter
    elif $reached; then
        if [[ "$pane" == shell ]]; then
            mark set-tab-title window_id "$name (lost)"
            ! $connected || ended="$ended_text"
        fi
        say "Lost the connection to $name. Trying again in $delay seconds. Press Enter to try now."
        wait_enter "$delay"
        delay=$(( delay < 30 ? delay * 2 : 60 ))
    else
        say "Could not connect to $name. The reason is above. Press Enter to try again."
        wait_enter
    fi
    [[ "$mode" != plain ]] || mode=tmux
done
