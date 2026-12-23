#!/usr/bin/env bats
# What happens to the shells: closing, crashing, no tmux, lost connections.

load helper
setup() { start_desktop; }
teardown() { stop_desktop; }

ask_to_close() {
    k action close_os_window
    until_ok 5 eval 'k ls | grep -q "ask"'
}

nothing_left() { refute pgrep -f "$T/state/sshl|sshl-(pane|strip|updates|hosts).sh .*(${IP_pve01//./[.]})|root@${IP_pve01//./[.]}"; }

@test "closing the window or a crash of kitty leaves the job running and nothing on the PC (AC1, AC2, AC23)" {
    host pve01 12
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    send "$IP_pve01" 'i=0; while sleep 0.2; do echo "job $((i+=1))"; done\n'
    until_ok 5 shows shell "$IP_pve01" 'job 3'

    ask_to_close
    key y
    until_ok 5 nothing_left
    seen="$(on "$ID_pve01" tmux -L sshl capture-pane -p -t main | grep . | tail -n 1)"
    until_ok 5 eval '[[ "$(on "$ID_pve01" tmux -L sshl capture-pane -p -t main | grep . | tail -n 1)" != "$seen" ]]'

    open_sshl
    until_ok 10 shows shell "$IP_pve01" "$seen"
    pkill -KILL -f -- "--listen-on unix:$T/state"
    until_ok 5 nothing_left
    open_sshl
    until_ok 10 shows shell "$IP_pve01" "$seen"
}

@test "a host without tmux is marked until tmux is installed (AC3, AC4, w2, w3)" {
    host pve01 13
    host pve02 12 'mv /usr/bin/tmux /root/'
    open_sshl
    until_ok 10 is 'NO TMUX: closing or dropping ends this shell' title "$IP_pve02"
    until_ok 5 shows shell "$IP_pve02" 'tmux is not installed on pve02, so this is a plain shell. It ends if you close the window or the connection drops. To protect it, install tmux on pve02, then press Ctrl+Shift+R here.'
    until_ok 5 shows shell "$IP_pve02" '~#'
    # Seen from the tab of pve01, and from its own.
    until_ok 5 tab_bar_has 'srgb(95,0,48)'
    k focus-tab --match 'title:^pve02$'
    until_ok 5 tab_bar_has 'srgb(215,0,95)'
    send "$IP_pve02" 'printf "\\e]2;hello\\a"; seq 300; clear; echo cle""ared\n'
    until_ok 5 shows shell "$IP_pve02" cleared
    is 'NO TMUX: closing or dropping ends this shell' title "$IP_pve02"
    is pve02 tab_title "$IP_pve02"
    tab_bar_has 'srgb(215,0,95)'

    on "$ID_pve02" mv /root/tmux /usr/bin/
    key ctrl+shift+r
    until_ok 10 on_quiet "$ID_pve02" tmux -L sshl has-session -t main
    until_ok 5 refute tab_bar_has 'srgb(215,0,95)'
    until_ok 5 eval '[[ "$(title "$IP_pve02")" == pve02* ]]'
}

@test "tmux that cannot start counts as no tmux (AC5, w4)" {
    host pve01 12 'printf "#!/bin/sh\necho tmux is broken >&2; exit 1\n" > /usr/bin/tmux'
    open_sshl
    until_ok 10 shows shell "$IP_pve01" 'tmux is broken tmux on pve01 did not start, so this is a plain shell. It ends if you close the window or the connection drops. The message from tmux is above.'
    until_ok 5 is 'NO TMUX: closing or dropping ends this shell' title "$IP_pve01"
    until_ok 5 tab_bar_has 'srgb(215,0,95)'
    until_ok 5 shows shell "$IP_pve01" '~#'
}

@test "a host that reboots gets a new shell that says so (AC6, w7, w8)" {
    host pve01 12
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    docker kill "$ID_pve01"
    until_ok 5 shows shell "$IP_pve01" 'Lost the connection to pve01. Trying again in 5 seconds. Press Enter to try now.'
    until_ok 5 is 'pve01 (lost)' tab_title "$IP_pve01"
    docker start "$ID_pve01"
    until_ok 30 shows shell "$IP_pve01" 'The earlier shell on pve01 has ended, probably because the host restarted. This is a new one.'
    until_ok 5 is pve01 tab_title "$IP_pve01"
    until_ok 30 shows command "$IP_pve01" 'Load average'
}

@test "a network that drops without a word shows within 45 seconds and comes back by itself (AC7, w5, w6)" {
    host pve01 12
    host pve02 12 'rm /usr/bin/tmux'
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 shows shell "$IP_pve02" '~#'
    send "$IP_pve01" 'echo before-the-drop\n'
    until_ok 5 shows shell "$IP_pve01" before-the-drop
    docker pause "$ID_pve01" "$ID_pve02"
    until_ok 45 is 'pve01 (lost)' tab_title "$IP_pve01"
    until_ok 5 is 'pve02 (lost)' tab_title "$IP_pve02"
    shows shell "$IP_pve02" 'Lost the connection to pve02. It has no tmux, so that shell and anything running in it has ended. Press Enter to open a new one.'
    docker unpause "$ID_pve01" "$ID_pve02"
    until_ok 60 is pve01 tab_title "$IP_pve01"
    until_ok 5 shows shell "$IP_pve01" 'before-the-drop'
}

refuse_logins() {
    on "$1" sh -c 'echo "PasswordAuthentication no" > /etc/ssh/sshd_config.d/x.conf; rm /root/.ssh/authorized_keys; kill -HUP 1'
}

@test "a refused login is never repeated (AC8, w9)" {
    host pve01 12
    host pve02 12
    refuse_logins "$ID_pve02"
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 shows shell "$IP_pve02" 'Permission denied (publickey). Could not connect to pve02. The reason is above. Press Enter to try again.'

    # The same after the host was reached: the connection drops, and the key is gone.
    refuse_logins "$ID_pve01"
    on "$ID_pve01" pkill -f '^sshd: root'
    until_ok 20 shows shell "$IP_pve01" 'Permission denied (publickey). Could not connect to pve01. The reason is above. Press Enter to try again.'
    until_ok 20 shows command "$IP_pve01" 'Could not connect to pve01.'
    refute shows shell "$IP_pve02" 'Trying again'
    refute pgrep -f "ssh .*root@${IP_pve01//./[.]}"
    [[ "$(text shell "$IP_pve01" | grep . | tail -n 1)" == "Could not connect to pve01."* ]]
}

@test "typing exit ends the shell, and Enter opens a new one (w10)" {
    host pve01 13
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    send "$IP_pve01" 'exit\n'
    until_ok 5 shows shell "$IP_pve01" 'You closed the shell on pve01. Press Enter to open a new one.'
    key Return
    until_ok 5 shows shell "$IP_pve01" '~#'
    refute shows shell "$IP_pve01" 'The earlier shell'
}
