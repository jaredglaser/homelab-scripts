#!/usr/bin/env bats
# The window: the strip, the keys, the lists, the tab order, and who may control kitty.

load helper
setup() { start_desktop; }
teardown() {
    for socket in first homelab; do TMUX_TMPDIR="$T" tmux -L "$socket" kill-server 2>/dev/null || true; done
    stop_desktop
}

list_shows() { k get-text --match cmdline:sshl-hosts.sh | tr '\n' ' ' | tr -s ' ' | grep -qF -- "$1"; }
no_list() { refute k ls --match cmdline:sshl-hosts.sh; }
cached() { cut -f1 "$SSHL_DIR_OVERRIDE/ips.cache" | tr '\n' ' '; }
ignored() { cut -f1 "$SSHL_DIR_OVERRIDE/ignored.cache" | tr '\n' ' '; }
TICK='Ticked hosts get a tab. Tab or right-click ticks a host, Enter applies, Esc cancels.'

tabs_line() { tabs | grep -v sshl-strip | tr '\n' ' ' | sed 's/ $//'; }
windows() { k ls | grep -c '"cmdline"'; }

@test "each entry of the strip runs its action and gives the keyboard back (AC14, w12)" {
    host pve01 13
    host pve02 13
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 shows shell "$IP_pve02" '~#'
    is 'Ctrl+Shift+  K all keys  J jump to host  S scan for hosts  I ignored hosts  R reconnect' \
        k get-text --match cmdline:sshl-strip.sh

    typing_reaches() {
        type_text "echo $2"
        key Return
        until_ok 5 shows shell "$1" "$2 $2"
    }
    count="$(windows)"
    # A slow press, which kitty itself does not take for a click.
    point 15 44     # K all keys
    xdotool mousedown 1 sleep 0.8 mouseup 1
    until_ok 5 eval 'k get-text | grep -q "Action aliases"'
    [[ "$(k get-text | grep -oE 'all_keys|jump_to_host|scan_for_hosts|ignored_hosts|reconnect|copy_to_clipboard' | sort -u | wc -l)" -ge 5 ]]
    key Escape
    # The list clears its text a moment before it is gone.
    until_ok 5 is "$count" windows
    typing_reaches "$IP_pve01" after-keys

    click 28 44     # J jump to host
    until_ok 5 eval 'k get-text | grep -q "Choose a tab"'
    type_text 2
    until_ok 5 eval 'k ls --match "state:focused" | grep -q "SSHL_HOST\": \"$IP_pve02"'
    typing_reaches "$IP_pve02" after-jump

    : > "$T/found"
    click 45 44     # S scan for hosts
    until_ok 5 list_shows "Scan of 192.0.2.0/24 found no new hosts. $TICK"
    key Escape
    until_ok 5 no_list
    typing_reaches "$IP_pve02" after-scan

    click 65 44     # I ignored hosts
    until_ok 5 k ls --match cmdline:sshl-hosts.sh
    key Return
    until_ok 5 no_list
    typing_reaches "$IP_pve02" after-ignored

    client() { on "$ID_pve02" tmux -L sshl list-clients -t main -F '#{client_pid}'; }
    old="$(client)"
    click 82 44     # R reconnect
    until_ok 10 eval '[[ -n "$(client)" && "$(client)" != "$old" ]]'
    until_ok 5 shows shell "$IP_pve02" 'after-ignored after-ignored'
    typing_reaches "$IP_pve02" after-reconnect
}

@test "unticking a host closes its tab, keeps its shell running, and the ignored list brings it back (AC21, w13, w14, w17)" {
    host pve01 13
    host pve02 13
    host pve03 13
    # pve03 is found by the scan, and has no tab yet.
    sed -i '$d' "$SSHL_DIR_OVERRIDE/ips.cache"
    printf '%s\n' "$IP_pve01" "$IP_pve02" "$IP_pve03" > "$T/found"
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    send "$IP_pve01" 'sleep 4321\n'
    until_ok 5 on_quiet "$ID_pve01" pgrep -f 'sleep 4321'

    key ctrl+shift+s
    until_ok 10 list_shows "$TICK"
    until_ok 5 list_shows "$IP_pve03 pve03 (new)"
    list_shows '(2)'
    # The list runs in a tab of its own, so the host's tab closing under it is safe.
    row="$(k get-text --match cmdline:sshl-hosts.sh | grep -n 'pve01' | cut -d: -f1)"
    click 10 $(( row + 1 )) 3
    until_ok 5 list_shows '(1)'
    row="$(k get-text --match cmdline:sshl-hosts.sh | grep -n 'pve03' | cut -d: -f1)"
    click 10 $(( row + 1 )) 3
    until_ok 5 list_shows '(2)'
    key Return
    until_ok 10 no_list
    [[ "$(tabs | tr '\n' ' ')" == "pve02 pve03 " ]]
    [[ "$(cached)" == "$IP_pve02 $IP_pve03 " && "$(ignored)" == "$IP_pve01 " ]]
    until_ok 10 shows shell "$IP_pve03" '~#'
    until_ok 10 shows command "$IP_pve03" 'Load average'
    on_quiet "$ID_pve01" pgrep -f 'sleep 4321'

    key ctrl+shift+i
    until_ok 5 list_shows 'Tick a host to offer it again in the next scan. Tab or right-click ticks, Enter applies, Esc cancels.'
    key Tab
    key Return
    until_ok 5 no_list
    [[ -z "$(ignored)" ]]

    key ctrl+shift+s
    until_ok 10 list_shows "$IP_pve01 pve01 (new)"
    until_ok 5 list_shows '(2)'
    key Tab Tab
    until_ok 5 list_shows '(0)'
    key Return
    until_ok 5 list_shows 'At least one host needs a tab, so nothing was changed.'
    key Return
    until_ok 5 no_list
    [[ "$(cached)" == "$IP_pve02 $IP_pve03 " && -z "$(ignored)" ]]
}

# Drags the tab of pve01 behind pve03. On a busy machine kitty can still be
# starting the drag when the button is let go, so it may take another one.
move_pve01() {
    local before
    before="$(tabs_line)" before="${before%%pve01*}"
    [[ "$(tabs_line)" == "pve02 pve03 pve01" ]] && return
    # Each tab is ten cells wide.
    drag $(( $(wc -w <<< "$before") * 10 + 5 )) 0 27 0
    until_ok 2 is 'pve02 pve03 pve01' tabs_line
}

@test "a dragged tab keeps its place after a crash (AC13)" {
    for name in pve01 pve02 pve03; do host "$name" 13; done
    open_sshl
    for ip in "$IP_pve01" "$IP_pve02" "$IP_pve03"; do until_ok 30 eval '[[ "$(title "$ip")" == *updates ]]'; done
    # A scan that is saving its hosts holds this lock. Nothing changes in the window after the drag.
    exec 6>"$T/state/sshl/hosts.lock"
    flock 6
    until_ok 20 move_pve01
    sleep 1
    is "$IP_pve01 $IP_pve02 $IP_pve03 " cached
    exec 6>&-
    until_ok 5 is "$IP_pve02 $IP_pve03 $IP_pve01 " cached
    pkill -KILL -f -- "--listen-on unix:$T/state"
    open_sshl
    [[ "$(tabs | tr '\n' ' ')" == "pve02 pve03 pve01 " ]]
}

# on_host <id>: puts stdin on the host as the script /x.
on_host() { docker exec -i "$1" sh -c 'cat > /x'; }

@test "a program on a host cannot control kitty (AC15)" {
    host pve01 13
    host pve02 13 'rm /usr/bin/tmux'
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    until_ok 10 shows shell "$IP_pve02" '~#'
    before="$(tabs)" count="$(windows)"
    for host in pve01 pve02; do
        ip="IP_$host" id="ID_$host"
        docker cp -q "$(readlink -f "$(command -v kitten)")" "${!id}:/usr/bin/kitten"
        on_host "${!id}" <<'E'
send() {
    printf '\033P@kitty-%s\033\\' "$1"
    # The way a program inside tmux talks to the terminal around it.
    printf '\033Ptmux;\033\033P@kitty-%s\033\033\\\033\\' "$1"
}
send 'cmd{"cmd":"set-tab-title","version":[0,51,0],"no_response":true,"payload":{"title":"hacked"}}'
send 'cmd{"cmd":"launch","version":[0,51,0],"no_response":true,"payload":{"args":["sh"],"type":"tab"}}'
send 'cmd{"cmd":"close-tab","version":[0,51,0],"no_response":true,"payload":{}}'
send 'clone|0:pid=1,shell=c2g=,a=LS10eXBlPXRhYg=='
send 'clone|'
# Asks for what is on the PC's clipboard.
printf '\033]52;c;?\007'
# Opens a tab with an editor where it can. With --hold a shell of the PC follows it.
echo hello > /note
timeout --foreground 3 kitten edit-in-kitty --type=tab --title hacked --hold /note
# A forged mark of sshl's own, and a title.
printf '\033]1337;SetUserVar=SSHL_HOST=MQ==\007\033]2;hacked\007'
clear
echo all-read
E
        send "${!ip}" 'sh /x\n'
        until_ok 15 shows shell "${!ip}" all-read
        [[ "$(tabs)" == "$before" && "$(windows)" == "$count" ]]
    done
    refute grep -qE 'hacked|/note' <(k ls | grep -E '"title"|note')
}

@test "the editor of the PC stays closed to a host even if kitty renames its handler (AC15)" {
    printf '#!/bin/sh\ntouch %s/edited\nsleep 60\n' "$T" > "$T/ed"
    chmod +x "$T/ed"
    export EDITOR="$T/ed" VISUAL="$T/ed"
    sed -i '/^Window.handle_remote_edit/d' "$SSHL/kitty/watcher.py"
    host pve01 13 'rm /usr/bin/tmux'
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    docker cp -q "$(readlink -f "$(command -v kitten)")" "$ID_pve01:/usr/bin/kitten"
    on_host "$ID_pve01" <<< 'echo x > /note; timeout --foreground 3 kitten edit-in-kitty --type=tab /note; clear; echo all-read'
    send "$IP_pve01" 'sh /x\n'
    until_ok 15 shows shell "$IP_pve01" all-read
    until_ok 5 is 'pve01' tabs_line
    refute test -e "$T/edited"
}

@test "your own kitty is not affected (AC16)" {
    host pve01 13
    mkdir -p "$HOME/.config/kitty"
    echo 'background #112233' > "$HOME/.config/kitty/kitty.conf"
    find "$HOME" -path "*itty*" -type f -exec md5sum {} + > "$T/before"
    open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    find "$HOME" -path "*itty*" -type f -exec md5sum {} + > "$T/after"
    cmp "$T/before" "$T/after"

    kitty --listen-on "unix:$T/own.sock" -o allow_remote_control=yes -o update_check_interval=0 sleep 1000 >/dev/null 2>&1 &
    own="unix:$T/own.sock"
    until_ok 10 kitten @ --to "$own" ls
    kitten @ --to "$own" get-colors | grep -q 'background *#112233'
    [[ "$(kitten @ --to "$own" ls | grep -c '"cmdline"')" == 2 ]]    # its one window and the program in it
    refute kitten @ --to "$own" get-text --match cmdline:sshl
    refute kitten @ --to "$own" action scan_for_hosts
    kill %%
}

@test "F1 to F10 reach htop, and Enter runs it again after it ends (AC12, w11)" {
    host pve01 13
    open_sshl
    until_ok 10 shows command "$IP_pve01" 'Load average'
    k focus-window --match "$(pane command "$IP_pve01")"
    press() { if [[ "$1" == F* ]]; then f_key "${1#F}"; else key "$1"; fi; }
    opens() { press "$1"; until_ok 5 shows command "$IP_pve01" "$2"; }
    leaves() { press "$1"; until_ok 5 refute shows command "$IP_pve01" "$2"; }
    opens F1 'Released under the GNU'
    leaves Escape 'Released under the GNU'
    opens F2 'Categories'
    leaves F10 'Categories'
    opens F3 'Search:'
    leaves Escape 'Search:'
    opens F4 'Filter:'
    # Down to one process, for F7 and F8.
    type_text /usr/sbin/sshd
    leaves Return 'Filter:'
    opens F5 'F5List'      # the label of F5 while the tree shows
    leaves F5 'F5List'
    opens F6 'Sort by'
    leaves Escape 'Sort by'
    nice() { on "$ID_pve01" ps -o ni= -p 1 | tr -d ' '; }
    press F8
    until_ok 5 is 1 nice
    press F7
    until_ok 5 is 0 nice
    opens F9 'Send signal:'
    leaves Escape 'Send signal:'
    opens F10 'htop on pve01 has ended. Press Enter to run it again.'
    key Return
    until_ok 10 shows command "$IP_pve01" 'Load average'
}

@test "a second sshl brings up the open window (w20)" {
    host pve01 13
    open_sshl
    [[ "$("$SSHL/sshl")" == 'sshl is already open. Switched to its window.' ]]
    [[ "$(pgrep -c -f -- "--listen-on unix:$T/state")" == 1 ]]
}

@test "the first run offers every host, and the ones you untick are left out (w13)" {
    host pve01 13
    host pve02 13
    rm "$SSHL_DIR_OVERRIDE/ips.cache"
    printf '%s\n' "$IP_pve01" "$IP_pve02" > "$T/found"
    # Any terminal will do for the first run. This one is a tmux of the test's own.
    export TMUX_TMPDIR="$T"
    term() { tmux -L first "$@"; }
    first_shows() { term capture-pane -p | tr '\n' ' ' | tr -s ' ' | grep -qF -- "$1"; }
    term -f /dev/null new-session -d -x 60 -y 20 "'$SSHL/sshl'; echo finished; sleep 1000"
    until_ok 10 first_shows "$TICK"
    until_ok 5 first_shows '(2)'
    first_shows "$IP_pve01 pve01"
    term send-keys Tab
    until_ok 5 first_shows '(1)'
    term send-keys Enter
    until_ok 10 first_shows finished
    [[ "$(tabs)" == pve02 ]]
    [[ "$(cached)" == "$IP_pve02 " && "$(ignored)" == "$IP_pve01 " ]]
}

@test "a host list that cannot be saved does not hold up kitty (AC13, w18)" {
    host pve01 13
    host pve02 13
    host pve03 13
    open_sshl
    for ip in "$IP_pve01" "$IP_pve02" "$IP_pve03"; do until_ok 10 shows shell "$ip" '~#'; done
    mkdir "$SSHL_DIR_OVERRIDE/ignored.cache.tmp"
    printf '%s\n' "$IP_pve01" "$IP_pve02" "$IP_pve03" > "$T/found"
    key ctrl+shift+s
    until_ok 10 list_shows '(3)'
    key Tab
    until_ok 5 list_shows '(2)'
    key Return
    until_ok 5 list_shows 'so nothing was changed.'
    # The message is still open. kitty saves a moved tab and goes on.
    k focus-tab --match title:pve01
    k action move_tab_forward
    until_ok 5 is "$IP_pve02 $IP_pve01 $IP_pve03 " cached
}

@test "a second sshl from inside another kitty leaves the tab as it is (w20)" {
    host pve01 13
    host pve02 13
    open_sshl
    k focus-tab --match title:pve02
    first="$(k ls --match "$(pane shell "$IP_pve01")" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["tabs"][0]["windows"][0]["id"])')"
    KITTY_WINDOW_ID="$first" "$SSHL/sshl"
    k ls --match state:focused | grep -q "SSHL_HOST\": \"$IP_pve02"
}

@test "the old version runs with a config and hosts of this one (AC19, AC26)" {
    host pve01 13
    host pve02 13
    rm "$SSHL_DIR_OVERRIDE/config"
    run "$SSHL/sshl"
    [[ "$output" == 'Created config from config.example.'* ]]

    mkdir "$T/old"
    git -C "$E2E/../../.." archive --format=tar 43685d893190081ad852cad3e45b90a3efe70a08:sshl | tar -xf - -C "$T/old"
    cp "$SSHL_DIR_OVERRIDE"/{config,ips.cache} "$T/old/"
    printf '#!/bin/sh\nexit 0\n' > "$T/konsole"
    chmod +x "$T/konsole"
    old() { TMUX_TMPDIR="$T" tmux -L homelab "$@"; }
    run env -u SSHL_DIR_OVERRIDE TMUX_TMPDIR="$T" PATH="$T:$PATH" "$T/old/sshl"
    [[ "$status" -eq 0 && "$output" != *Warning* ]] || { echo "$output"; false; }
    [[ "$(old list-windows -t homelab -F '#{window_name} #{window_panes}' | tr '\n' ' ')" == 'pve01 2 pve02 2 ' ]]
    until_ok 10 eval 'old capture-pane -p -t homelab:pve01.0 | grep -q "root@pve01"'
}

@test "a folder whose path is too long for kitty's socket is an error, not a wait (w21)" {
    host pve01 13
    XDG_STATE_HOME="$T/state/$(printf 'x%.0s' {1..100})"
    mkdir -p "$XDG_STATE_HOME"
    run timeout 20 "$SSHL/sshl"
    [[ "$status" -eq 1 && "$output" == "Error: kitty stopped with status 1. Its output is in $XDG_STATE_HOME/sshl/kitty.log." ]] || { echo "$output"; false; }
    grep -q 'Invalid listen_on' "$XDG_STATE_HOME/sshl/kitty.log"
}

@test "the strip fills its line again after the window was narrow (AC14, w12)" {
    host pve01 13
    open_sshl
    strip() { k get-text --match cmdline:sshl-strip.sh | tr -s '\n' ' '; }
    until_ok 5 eval 'strip | grep -q "R reconnect"'
    xdotool windowsize "$WIN" $(( CELL_W * 25 )) $(( CELL_H * 45 ))
    until_ok 5 eval 'strip | grep -q "K all" && refute eval "strip | grep -q reconnect"'
    xdotool windowsize "$WIN" $(( CELL_W * 160 )) $(( CELL_H * 45 ))
    until_ok 5 eval 'strip | grep -q "R reconnect"'
}

@test "typing before the list is complete leaves every host ticked (AC21)" {
    for name in pve01 web02 web03; do host "$name" 13; done
    mkdir "$T/bin"
    printf '#!/bin/bash\n{ sleep 2; cat; } | "%s" "$@"\n' "$(command -v fzf)" > "$T/bin/fzf"
    chmod +x "$T/bin/fzf"
    PATH="$T/bin:$PATH" open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    cut -f1 "$SSHL_DIR_OVERRIDE/ips.cache" > "$T/found"
    key ctrl+shift+s
    until_ok 5 list_shows 'Esc cancels.'
    type_text pve
    until_ok 5 list_shows '1/3 (3)'
    key Return
    until_ok 5 no_list
    [[ "$(cached)" == "$IP_pve01 $IP_web02 $IP_web03 " && ! -s "$SSHL_DIR_OVERRIDE/ignored.cache" ]]
}

@test "several clicks on the strip open one scan, and leave the strip clean (AC14)" {
    host pve01 13
    printf '#!/bin/bash\nsleep 2\n' > "$T/nmap"
    chmod +x "$T/nmap"
    PATH="$T:$PATH" open_sshl
    until_ok 10 shows shell "$IP_pve01" '~#'
    for _ in 1 2 3 4; do click 45 44; done
    until_ok 5 list_shows 'Scanning'
    sleep 1
    is 1 eval 'k ls --match cmdline:sshl-hosts.sh | grep -c "\"is_self\""'
    is 'Ctrl+Shift+  K all keys  J jump to host  S scan for hosts  I ignored hosts  R reconnect' \
        k get-text --match cmdline:sshl-strip.sh
}
