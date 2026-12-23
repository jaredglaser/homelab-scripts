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

    # A count of updates that comes in late does not take the warning away.
    updates() {
        local id
        id="$(k ls --match "$(pane shell "$1")" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["tabs"][0]["windows"][0]["id"])')"
        echo 3 > "$T/state/sshl/updates/$1"
        KITTY_LISTEN_ON="unix:$T/state/sshl/kitty.sock" KITTY_WINDOW_ID="$id" "$SSHL/sshl-updates.sh" "root@$1" "$2" || true
    }
    # Not before the panes' own checks are done, which would write their count over this one.
    until_ok 30 eval '[[ "$(title "$IP_pve01")" == *updates && -s "$T/state/sshl/updates/$IP_pve02" ]]'
    updates "$IP_pve01" pve01
    updates "$IP_pve02" pve02
    is 'pve01 · 3 updates' title "$IP_pve01"
    is 'NO TMUX: closing or dropping ends this shell' title "$IP_pve02"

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

@test "a refused login of the updates check is not repeated by a reconnect (AC8)" {
    host pve01 12
    # Only the logins that nobody watches come without the key.
    echo "IdentityFile $T/none" > "$T/batch_config"
    refused() { docker logs "$ID_pve01" 2>&1 | grep -c 'preauth'; }
    before="$(refused || true)"
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 test -e "$T/state/sshl/updates/$IP_pve01"
    is $(( before + 1 )) refused
    for _ in 1 2; do
        client="$(on "$ID_pve01" tmux -L sshl list-clients -F '#{client_pid}')"
        key ctrl+shift+r
        until_ok 10 eval '[[ -n "$(on "$ID_pve01" tmux -L sshl list-clients -F "#{client_pid}")" ]] && refute is "$client" on "$ID_pve01" tmux -L sshl list-clients -F "#{client_pid}"'
    done
    refute until_ok 4 eval '(( $(refused) > before + 1 ))'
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

logins() { docker logs "$1" 2>&1 | grep -c '^Accepted'; }

@test "fish or tcsh as the login shell gets tmux like any other (AC3)" {
    host pve01 12 'usermod -s /usr/bin/fish root'
    host pve02 12 'usermod -s /bin/tcsh root'
    open_sshl
    for ip in "$IP_pve01" "$IP_pve02"; do
        until_ok 15 eval '[[ "$(title "$ip")" == *updates ]]'
        refute shows shell "$ip" 'NO TMUX'
    done
    is fish on "$ID_pve01" tmux -L sshl display -p -t main '#{pane_current_command}'
    is tcsh on "$ID_pve02" tmux -L sshl display -p -t main '#{pane_current_command}'
    is '' on "$ID_pve01" tmux -L sshl show-environment -t main -g TMUX 2>/dev/null

    # What fish and tcsh print first differs from a new shell after a restart of the host.
    docker kill "$ID_pve02"
    until_ok 5 is 'pve02 (lost)' tab_title "$IP_pve02"
    docker start "$ID_pve02"
    until_ok 30 shows shell "$IP_pve02" 'The earlier shell on pve02 has ended'
}

@test "a login shell that runs no commands gives a plain shell, not a loop of logins (AC3, w3)" {
    # As a router does: a prompt, and nothing for a command. One gives a status, one only closes.
    for n in 1 255; do
        host "router-$n" 12
        id="ID_router_$n"
        on "${!id}" sh -c "printf '#!/bin/sh\n[ \$# = 0 ] || exit $n\nexec sh\n' > /bin/router; chmod +x /bin/router; echo /bin/router >> /etc/shells; usermod -s /bin/router root"
    done
    open_sshl
    for ip in "$IP_router_1" "$IP_router_255"; do
        until_ok 15 is 'NO TMUX: closing or dropping ends this shell' title "$ip"
        send "$ip" 'echo at-the-pro""mpt\n'
        until_ok 5 shows shell "$ip" 'at-the-prompt'
    done
    until_ok 5 tab_bar_has 'srgb(215,0,95)'
    is 'NO TMUX: closing or dropping ends this shell' title "$IP_router_255"
    until_ok 15 shows command "$IP_router_255" 'htop on router-255 has ended. Press Enter to run it again.'
    seen="$(logins "$ID_router_255")"
    refute until_ok 8 eval '(( $(logins "$ID_router_1") > 5 || $(logins "$ID_router_255") > seen ))'
}

@test "Ctrl+Shift+R on a dead connection still says it is lost and comes back by itself (AC7)" {
    host pve01 12
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    send "$IP_pve01" 'echo before-the-drop\n'
    until_ok 5 shows shell "$IP_pve01" before-the-drop
    docker pause "$ID_pve01"
    key ctrl+shift+r
    until_ok 45 is 'pve01 (lost)' tab_title "$IP_pve01"
    docker unpause "$ID_pve01"
    until_ok 60 is pve01 tab_title "$IP_pve01"
    until_ok 5 shows shell "$IP_pve01" 'before-the-drop'
    refute shows shell "$IP_pve01" 'The earlier shell'
}

@test "Ctrl+Shift+R reconnects the focused pane only, however often it is pressed (AC4)" {
    host pve01 12 'rm /usr/bin/tmux'
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 shows command "$IP_pve01" 'Load average'
    send "$IP_pve01" 'sleep 7777\n'
    until_ok 5 on_quiet "$ID_pve01" pgrep -f '^sleep 7777'

    k focus-window --match "$(pane command "$IP_pve01")"
    htop() { on "$ID_pve01" pgrep -x htop; }
    new_htop() { [[ -n "$(htop)" && "$(htop)" != "$old" ]]; }
    old="$(htop)"
    for _ in {1..5}; do xdotool key ctrl+shift+r; done
    until_ok 10 new_htop
    old="$(htop)"
    click 82 44     # R reconnect, in the strip
    until_ok 10 new_htop
    until_ok 5 shows command "$IP_pve01" 'Load average'
    on_quiet "$ID_pve01" pgrep -f '^sleep 7777'

    k focus-window --match "$(pane shell "$IP_pve01")"
    key ctrl+shift+r
    until_ok 5 refute on_quiet "$ID_pve01" pgrep -f '^sleep 7777'
    until_ok 10 shows shell "$IP_pve01" '~#'
}

@test "a login that the jump host refuses is not repeated (AC8)" {
    host jump 12
    host pve01 12
    printf 'Match host %s\n  ProxyJump root@%s\n' "$IP_pve01" "$IP_jump" >> "$T/ssh_config"
    # The ssh that -J starts reads the same config.
    sed -i "\\|$IP_jump|d" "$SSHL_DIR_OVERRIDE/ips.cache"
    open_sshl
    until_ok 15 shows shell "$IP_pve01" '~#'
    refuse_logins "$ID_jump"
    # sshd closes such a connection without a word about the reason.
    on "$ID_jump" sh -c 'echo "MaxAuthTries 0" >> /etc/ssh/sshd_config.d/x.conf; kill -HUP 1; pkill -f "^sshd: root"'
    until_ok 20 shows shell "$IP_pve01" 'Could not connect to pve01.'
    until_ok 20 shows command "$IP_pve01" 'Could not connect to pve01.'
    seen="$(docker logs "$ID_jump" 2>&1 | wc -l)"
    # Longer than the first wait before a retry.
    refute until_ok 8 eval '(( $(docker logs "$ID_jump" 2>&1 | wc -l) > seen ))'
}

@test "a RemoteCommand in your ssh config does not get in the way (AC19)" {
    host pve01 12
    printf 'RemoteCommand echo from-the-config\nRequestTTY yes\n' >> "$T/ssh_config"
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 shows command "$IP_pve01" 'Load average'
    until_ok 20 eval '[[ "$(title "$IP_pve01")" == *updates ]]'
}

@test "a tmux server that hangs counts as tmux that did not start (AC5, w4)" {
    host pve01 12
    on "$ID_pve01" tmux -L sshl new-session -d -s main
    on "$ID_pve01" pkill -STOP -x 'tmux: server'
    open_sshl
    until_ok 20 shows shell "$IP_pve01" 'tmux on pve01 did not start, so this is a plain shell.'
    until_ok 5 shows shell "$IP_pve01" '~#'
}
