#!/usr/bin/env bats
# The hidden tmux, on every tmux that Debian 11, 12 and 13 ship (AC20).

load helper
setup() { start_desktop; }
teardown() { [[ -z "${kitty:-}" ]] || kill -CONT "$kitty"; stop_desktop; }

numbers_on_screen() { text shell "$IP_pve01" | grep -oE '^[0-9]+( |$)' | tr -d ' '; }

check_tmux() {
    host pve01 "$1"
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'

    # AC10: every line can be reached, and the first key only leaves scrolling.
    type_text 'seq 1001 1200; echo end; '
    key Return
    until_ok 5 shows shell "$IP_pve01" '1200 end'
    point 20 20
    local _ first last
    last=1201
    for _ in {1..40}; do
        first="$(numbers_on_screen | head -n 1)"
        [[ -z "$(comm -23 <(seq "$first" $(( last - 1 ))) <(numbers_on_screen))" ]]
        (( first > 1001 )) || break
        last="$first"
        xdotool click --repeat 10 --delay 5 4
        until_ok 5 eval "(( \$(numbers_on_screen | head -n 1) < $last ))"
        until_ok 5 steady
    done
    (( first == 1001 ))
    type_text 'xecho typed-$((40+2))'
    key Return
    until_ok 5 shows shell "$IP_pve01" 'typed-42'
    refute shows shell "$IP_pve01" 'xecho'

    # AC11: a drag copies, at the prompt and while scrolled up. Shift and drag is kitty's own.
    send "$IP_pve01" 'clear; echo copy-this-text; seq 2001 2020; echo done\n'
    until_ok 5 shows shell "$IP_pve01" '2020 done'
    drag 0 2 20 2
    until_ok 5 is copy-this-text clipboard
    xdotool click --repeat 3 --delay 5 4
    until_ok 5 is 1 on "$ID_pve01" tmux -L sshl display -p -t main '#{pane_in_mode}'
    local row
    row="$(text shell "$IP_pve01" | grep -n '^copy-this-text' | tail -n 1 | cut -d: -f1)"
    drag 5 $(( row + 1 )) 9 $(( row + 1 ))
    until_ok 5 is this clipboard
    until_ok 5 is 0 on "$ID_pve01" tmux -L sshl display -p -t main "#{pane_in_mode}"
    xdotool keydown shift
    drag 0 2 4 2
    xdotool keyup shift
    until_ok 5 is copy k get-text --extent selection

    # AC9: a tmux of your own keeps its keys and config and is a different one.
    on "$ID_pve01" sh -c 'echo "set -g status-left MINE" > /root/.tmux.conf'
    send "$IP_pve01" 'q\nclear; tmux\n'
    until_ok 5 shows shell "$IP_pve01" MINE
    key ctrl+b
    key c
    until_ok 5 is 2 on "$ID_pve01" tmux display -p '#{session_windows}'
    is 1 on "$ID_pve01" tmux -L sshl display -p -t main '#{session_windows}'
    send "$IP_pve01" 'tmux kill-server\n'
    # Until it has closed, that tmux reads what is typed.
    until_ok 5 shows shell "$IP_pve01" '[server exited] root@pve01:~#'

    send "$IP_pve01" 'seq 60000 | tail -n 55000; echo long\n'
    until_ok 20 shows shell "$IP_pve01" '60000 long'
    (( $(on "$ID_pve01" tmux -L sshl display -p -t main '#{history_size}') >= 45000 ))
    is 50000 on "$ID_pve01" tmux -L sshl show -gv history-limit

    # The shell's own end is told apart from a lost connection on each version.
    send "$IP_pve01" 'exit\n'
    until_ok 5 shows shell "$IP_pve01" 'You closed the shell on pve01.'
}

steady() {
    local seen
    seen="$(numbers_on_screen)"
    [[ "$(numbers_on_screen)" == "$seen" ]]
}

@test "Debian 11: scrolling, copying and your own tmux (AC9, AC10, AC11, AC20)" { check_tmux 11; }
@test "Debian 12: scrolling, copying and your own tmux (AC9, AC10, AC11, AC20)" { check_tmux 12; }
@test "Debian 13: scrolling, copying and your own tmux (AC9, AC10, AC11, AC20)" { check_tmux 13; }

@test "an answer from kitty that comes late is not typed into the shell (AC20)" {
    host pve01 11
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    on "$ID_pve01" pkill -f '^sshd: root'
    until_ok 5 shows shell "$IP_pve01" 'Trying again in'
    refute shows shell "$IP_pve01" '~#'
    # A kitty that stands still while tmux attaches, as on a PC under load.
    kitty="$(pgrep -f -- "^kitty --listen-on unix:$T/state")"
    kill -STOP "$kitty"
    until_ok 15 eval '[[ -n "$(on "$ID_pve01" tmux -L sshl list-clients)" ]]'
    sleep 1.5
    kill -CONT "$kitty"
    # tmux asks before it draws, so kitty has answered once the prompt is back.
    until_ok 5 shows shell "$IP_pve01" '~#'
    send "$IP_pve01" 'echo $((40+2))-back\n'
    until_ok 5 shows shell "$IP_pve01" '~# echo $((40+2))-back 42-back'
}
