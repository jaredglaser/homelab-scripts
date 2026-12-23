#!/usr/bin/env bash
# Runs in both panes of a host's tab: "sshl-pane.sh shell <ip>" on the left and
# "sshl-pane.sh command <ip>" on the right. Connects, falls back, reconnects.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/sshl-lib.sh"

pane="$1" ip="$2"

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
          -o ControlPath=none -o PermitLocalCommand=yes -o "LocalCommand=kill -USR1 $$")

# Runs on the host through its login shell, so it may hold no single quote.
# TERM is xterm-256color (kitty.conf), and every option here exists in tmux 3.1.
remote='
t() { tmux -u -L sshl "$@"; }
command -v tmux >/dev/null || exit 42
t has-session -t =main 2>/dev/null ||
t -f /dev/null start-server \; source-file - \; new-session -d -s main "${1:+echo \"$1\"; }exec env -u TMUX -u TMUX_PANE \"\${SHELL:-/bin/sh}\" -l" <<EOF || exit 43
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
t attach -t =main && exit
t has-session -t =main 2>/dev/null && exit 43
exit 1'

say() { printf '\n\033[33m%s\033[0m\n' "$(fold -s -w "$(tput cols)" <<< "$1")"; }

wait_enter() {
    read -rs ${1:+-t "$1"}
    (( $? != 1 )) || exit   # 1 is a closed window, more than 128 a timeout
}

mark() {
    kitten @ "$1" --match "$2:$KITTY_WINDOW_ID" "${@:3}" >/dev/null 2>&1
}

on_connected() {
    trapped=true connected=true reached=true
    [[ "$mode" == tmux ]] || return
    mark set-tab-title window_id "$name"
    mark set-tab-color window_id active_bg=NONE active_fg=NONE inactive_bg=NONE inactive_fg=NONE
    mark set-window-title id "$name"
    # Outside the pane's process group, so that Ctrl+Shift+R, which signals
    # the newest process in that group, reaches ssh and not this.
    [[ -z "$updates_pid" ]] || kill "$updates_pid" 2>/dev/null
    timeout 130 "$SSHL_DIR/sshl-updates.sh" "$target" "$name" </dev/null >/dev/null 2>&1 &
    updates_pid=$!
}

# Ctrl+Shift+R. The signal goes to the ssh in this pane, or to this script while it waits for Enter.
restart() {
    [[ "$mode" == tmux ]] && $connected && ended="$ended_text"
    [[ -z "$updates_pid" ]] || kill "$updates_pid" 2>/dev/null
    SSHL_ENDED="$ended" exec "${BASH_SOURCE[0]}" "$pane" "$ip"
}

# Runs a command as the pane's foreground program and sets rc. It is started in
# the background with the terminal as its input, because bash holds back a trap
# until a foreground command ends.
run() {
    local started=$SECONDS child status
    connected=false
    env --default-signal=INT,QUIT "$@" <&0 &
    child=$!
    # A trap ends the wait early, and the next wait gives the real status, or
    # 127 when the command had just ended.
    rc=127
    while trapped=false; wait "$child"; status=$?; (( status == 127 )) || rc=$status; $trapped; do :; done
    # A dropped connection leaves the terminal as the remote program set it:
    # raw, on the alternate screen, reporting the mouse.
    stty sane
    printf '\033[?1049l\033[?1000;1002;1003;1006;2004;1l\033[?25h\033[0m\r'
    (( SECONDS - started < 60 )) || delay=5
    (( rc != 128 + $(kill -l USR2) )) || restart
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
    local network='^ssh: |kex_exchange|banner exchange|stdio forwarding|Connection (timed|reset)'
    [[ "$errors" =~ $network && ! "$errors" =~ [Dd]enied|[Aa]uthentication ]] || reached=false
}

ended_text="The earlier shell on $name has ended, probably because the host restarted. This is a new one."
ended="${SSHL_ENDED:-}" connected=false reached=false delay=5 updates_pid=""
trap on_connected USR1
trap restart USR2
trap trapped=true INT
trap '[[ -z "$updates_pid" ]] || kill "$updates_pid" 2>/dev/null' EXIT
trap exit HUP TERM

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
        tmux)  argv=(ssh "${ssh_opts[@]}" -t "$target" "exec sh -c '$remote' sshl '$ended'") ;;
        plain) argv=(ssh "${ssh_opts[@]}" "$target") ;;
        *)     argv=(bash -c "$cmd") ;;
    esac
    if $reached; then run_retry "${argv[@]}"; else run "${argv[@]}"; fi

    if [[ "$mode" == tmux ]] && $connected && (( rc == 42 || rc == 43 || rc == 126 || rc == 127 )); then
        mark set-tab-color window_id active_bg=#d7005f active_fg=white inactive_bg=#5f0030 inactive_fg=white
        mark set-window-title id "NO TMUX: closing or dropping ends this shell"
        if (( rc == 43 )); then
            say "tmux on $name did not start, so this is a plain shell. It ends if you close the window or the connection drops. The message from tmux is above."
        else
            say "tmux is not installed on $name, so this is a plain shell. It ends if you close the window or the connection drops. To protect it, install tmux on $name, then press Ctrl+Shift+R here."
        fi
        mode=plain ended="" reached=false
        continue
    fi

    if [[ "$mode" == custom ]] || (( rc == 0 )) || { [[ "$mode" != tmux ]] && (( rc != 255 )); }; then
        if [[ "$pane" == shell && "$mode" != custom ]]; then
            say "You closed the shell on $name. Press Enter to open a new one."
        else
            say "$label on $name has ended. Press Enter to run it again."
        fi
        connected=false ended="" reached=false
        wait_enter
    elif $connected && [[ "$mode" == plain ]]; then
        mark set-tab-title window_id "$name (lost)"
        say "Lost the connection to $name. It has no tmux, so that shell and anything running in it has ended. Press Enter to open a new one."
        reached=false
        wait_enter
    elif $connected || $reached; then
        if $connected && [[ "$mode" == tmux ]]; then
            mark set-tab-title window_id "$name (lost)"
            ended="$ended_text"
        fi
        reached=true
        say "Lost the connection to $name. Trying again in $delay seconds. Press Enter to try now."
        wait_enter "$delay"
        delay=$(( delay < 30 ? delay * 2 : 60 ))
    else
        say "Could not connect to $name. The reason is above. Press Enter to try again."
        wait_enter
    fi
    [[ "$mode" != plain ]] || mode=tmux
done
