#!/usr/bin/env bash
# Runs in both panes of a host's tab: "sshl-pane.sh shell <ip>" on the left and
# "sshl-pane.sh command <ip>" on the right. Connects, falls back, reconnects.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

pane="$1" ip="$2"

# Ctrl+Shift+R. It ends the pane's program, and the loop at the end starts it
# again. The hangup goes to everything the program started, and to this script.
restart() {
    restarting=true
    kill -HUP 0
}
restarting=false
trap restart USR2
# A window that closes sends more than one hangup, and another one would cut the cleanup short.
trap '$restarting || { trap "" HUP TERM; exit; }' HUP TERM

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
ssh_opts=(-o LogLevel=INFO -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3
          -o ControlPath=none -o RemoteCommand=none -o PermitLocalCommand=yes -o "LocalCommand=kill -USR1 $$")

# Runs on the host. $1 is a line to print first in a new tmux session. It starts
# with a sign to kitty that it runs at all, which a router never gives.
# TERM is xterm-256color (kitty.conf), and every option here exists in tmux 3.1.
# Without XT@ that one asks kitty what it is, and types an answer that takes
# longer than a second into the shell.
# Its answers: 42 no tmux, 43 tmux did not start, 44 the shell ended by itself,
# 45 the session is gone for another reason. 44 comes from inside the session,
# after the shell, because tmux also ends when the host goes down.
remote='
printf "\033]1337;SetUserVar=host_ran=MQ==\007"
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
    sh -c "trap : INT QUIT; [ -z \"\$1\" ] || echo \"\$1\"
        env -u TMUX -u TMUX_PANE \"\${SHELL:-/bin/sh}\" -l
        [ -n \"\$(tmux list-clients)\" ] || sleep 1
        tmux detach-client -s main -E \"exit 44\"" sh "$1" <<EOF || exit 43
set -g history-limit 50000
set -g status off
set -g prefix None
set -g mouse on
set -g set-clipboard on
set -g mode-keys emacs
set -g default-terminal screen-256color
set -s escape-time 10
set -ga terminal-overrides ,xterm*:XT@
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
t attach -t =main && exit 45
[ $? = 44 ] && exit 44
t has-session -t =main 2>/dev/null && exit 43
exit 45'

say() { printf '\n\033[33m%s\033[0m\n' "$(fold -s -w "$(tput cols)" <<< "$1")"; }

mark() {
    kitten @ "$1" --match "$2:$KITTY_WINDOW_ID" "${@:3}" >/dev/null 2>&1
}

on_connected() {
    restarting=false login=true reached=true login_at=$SECONDS
    [[ "$kind" == tmux ]] || return
    ended="$ended_text"
    mark set-tab-title window_id "$name"
    mark set-tab-color window_id active_bg=NONE active_fg=NONE inactive_bg=NONE inactive_fg=NONE
    mark set-window-title id "$name"
    # timeout gives it a process group of its own, so Ctrl+Shift+R leaves it alone.
    timeout 130 "$SSHL_DIR/sshl-updates.sh" "$target" "$name" </dev/null >/dev/null 2>&1 &
}

# Runs a command in the pane and sets rc. bash holds back a trap until a
# foreground command ends, and wait can lose the status, or hang, when a signal
# comes just as the command ends. So this reads the status from a pipe, which
# also ends when a hangup takes the command.
exec 8>&1
await() {
    exec 9< <(trap "" INT QUIT; "$@" >&8; echo $?)
    while read -ru 9 rc; (( $? > 128 )); do :; done
    rc="${rc:-129}"
}

# wait_enter [seconds]. Without -icanon, Ctrl+D would count as a closed window.
wait_enter() {
    await bash -c 'stty -icanon; read -rs ${1:+-t "$1"}' _ "$@"
    stty sane
    (( rc != 1 )) || exit   # 1 is a closed window, more than 128 a timeout
}

# Runs ssh, or the pane's own command. Once the host was reached it keeps what
# ssh says, because that decides whether another try is allowed.
run() {
    login=false screen=""
    { : > "$log"; } 2>/dev/null
    if $reached_before; then
        exec 7<> <(:)
        await env --default-signal=INT,QUIT "$@" 2> >(trap "" HUP INT QUIT; tee >(exec >&7; tail -c 9999; printf '\0') >&8)
        IFS= read -rd '' -t 1 -u 7 screen
        $login || grep -asv '^debug1: ' "$log"
    else
        await env --default-signal=INT,QUIT "$@"
    fi
    # A dropped connection leaves the terminal as the remote program set it:
    # raw, on the alternate screen, reporting the mouse.
    stty sane
    printf '\033[?1049l\033[?1000;1002;1003;1006;2004;1l\033[?25h\033[0m\r'
    # After sshl's own script the last line is ssh's "Connection to ... closed.",
    # also when that was no loss. After anything else it can hold output.
    [[ "$kind $rc" != "tmux 4"[2-5] ]] || printf '\033[A\033[2K'
}

ended_text="The earlier shell on $name has ended, probably because the host restarted. This is a new one."
ended="" login=false login_at=0 reached=false known=false delay=5 state="" asked_again=false
trap on_connected USR1
trap : INT
# shellcheck disable=SC2046  # one number per word
trap 'kill $(jobs -p) 2>/dev/null' EXIT
# A file without a name, so that nothing can delete it and a crash leaves nothing.
file="$(mktemp "$STATE_DIR/ssh.XXXXXX" 2>/dev/null)" && exec 6<>"$file" && rm "$file"
log="/proc/$$/fd/6"

cmd="${host_right_cmd[$ip]:-$right_cmd}"
[[ "$pane" != shell ]] || cmd="${host_left_cmd[$ip]:-$left_cmd}"
cmd="$(fill "$cmd")"
label="${cmd##* }"
[[ "$label" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || label="$cmd"
kind=custom
[[ -n "$cmd" ]] || kind=tmux
if [[ "$pane" == command ]]; then
    printf '\033]2;%s\033\\' "$label"
    [[ "$cmd" != ssh\ * ]] || kind="command"
fi

while :; do
    restarting=false reached_before=$reached opts=("${ssh_opts[@]}")
    # The usual level does not tell how far a login came, and differs per version.
    ! $reached || opts=(-o LogLevel=DEBUG1 -E "$log" "${opts[@]}")
    # What was typed while the connection was gone must not run in the shell.
    # ssh reads the terminal only after this command, and takes the first one given.
    [[ "$state" != lost* && "$state" != again ]] ||
        opts=(-o "LocalCommand=kill -USR1 $$; bash -c 'stty -icanon; read -rsN 99999 -t 0.1; stty sane'" "${opts[@]}")
    case "$kind" in
        tmux)    run ssh "${opts[@]}" -t "$target" "$(for_any_shell "$remote" "$ended")" ;;
        plain)   run ssh "${opts[@]}" "$target" ;;
        command) run bash -c "ssh ${opts[*]@Q} ${cmd#ssh }" ;;
        custom)  run bash -c "$cmd" ;;
    esac
    if $login && (( SECONDS - login_at >= 2 )); then
        delay=5
        # With a left_cmd of your own, no script of sshl runs on the host to tell.
        [[ -z "${host_left_cmd[$ip]:-$left_cmd}" ]] || known=true
    fi
    ! $login || ! kitten @ ls --match "$(host_match "$ip") and var:host_ran=1" >/dev/null 2>&1 || known=true
    pane_state "$kind" "$rc" "$login" "$reached_before" "$known" "$screen" "$(cat "$log" 2>/dev/null)"
    # Without ssh's own words, or with only some of them, a refusal cannot be told.
    $login || ! $reached_before || [[ "$kind" == custom ]] ||
        { [[ -s "$log" ]] && echo >> "$log"; } 2>/dev/null || state=unreachable
    # A host that is not known yet may have refused the command, or the connection
    # dropped before it ran. A second try tells, once per connection that lasted.
    ! $login || (( SECONDS - login_at < 60 )) || asked_again=false
    if [[ "$kind $rc $login $known $asked_again" =~ ^(tmux|command)" 255 true false false"$ ]]; then
        state=again asked_again=true ended=""
    fi
    ! $restarting || state=again

    case "$state" in
        again) delay=5 ;;
        no_tmux|tmux_failed)
            mark set-tab-color window_id active_bg=#d7005f active_fg=white inactive_bg=#5f0030 inactive_fg=white
            mark set-window-title id "NO TMUX: closing or dropping ends this shell"
            why="tmux on $name did not start" hint="The message from tmux is above."
            [[ "$state" == tmux_failed ]] ||
                why="tmux is not installed on $name" hint="To protect it, install tmux on $name, then press Ctrl+Shift+R here."
            say "$why, so this is a plain shell. It ends if you close the window or the connection drops. $hint"
            kind=plain ended=""
            continue ;;
        lost)
            [[ "$pane" == command ]] || mark set-tab-title window_id "$name (lost)"
            say "Lost the connection to $name. Trying again in $delay seconds. Press Enter to try now."
            wait_enter "$delay"
            delay=$(( delay < 30 ? delay * 2 : 60 )) ;;
        closed) say "You closed the shell on $name. Press Enter to open a new one." ;;
        ended)  say "$label on $name has ended. Press Enter to run it again." ;;
        lost_plain)
            mark set-tab-title window_id "$name (lost)"
            say "Lost the connection to $name. It has no tmux, so that shell and anything running in it has ended. Press Enter to open a new one." ;;
        unreachable) say "Could not connect to $name. The reason is above. Press Enter to try again." ;;
    esac
    [[ "$state" == again || "$state" == lost ]] || { ended="" reached=false; wait_enter; }
    [[ "$kind" != plain ]] || kind=tmux
done
