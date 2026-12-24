#!/usr/bin/env bats

load test_helper

config_fails_with() {
    printf '%s\n' "subnet=192.0.2.0/24" "$1" > "$CONFIG"
    run bash -c 'source "$1/sshl-lib.sh"; load_config' _ "$SRC"
    [[ "$status" -ne 0 && "$output" == "$2" ]] || { echo "got: $output"; return 1; }
}

@test "names with a quote, a space or a line break never get past the reader (AC17)" {
    printf '192.0.2.1\tit'"'"'s\n192.0.2.2\ta b\n192.0.2.3\t$(id)\n192.0.2.4\t"\n192.0.2.5\tok-1.lan\n' > "$CACHE"
    source "$SRC/sshl-lib.sh"
    load_config
    read_hosts
    [[ "$(for ip in "${ips[@]}"; do name_of "$ip"; echo; done | tr '\n' ' ')" == \
        "192.0.2.1 192.0.2.2 192.0.2.3 192.0.2.4 ok-1.lan " ]]
    refute valid_name $'a\nb'
    refute valid_name '-x'
}

@test "a host that reports a bad name is listed and opened by its address (AC17)" {
    echo 192.0.2.9 > "$CACHE"
    found 192.0.2.1 192.0.2.2 192.0.2.3
    stub hostname 'printf "$REPORTED\n"'
    stub ssh 'case "$*" in
        -G*) exit ;;
        *@192.0.2.1*) echo "a banner"; export REPORTED="x; touch \$T/ran" ;;
        *@192.0.2.3*) export REPORTED="nas\nevil" ;;
        *) export REPORTED=web ;;
    esac
    bash -c "${!#}"'
    stub fzf 'cat > "$T/list"; printf "192.0.2.1\tx\n192.0.2.2\tx\n"'
    stub kitten 'case "$2" in ls) exit 1 ;; launch) echo 7 ;; esac'
    "$SRC/sshl-hosts.sh" scan
    grep -qP '^192.0.2.1\t192.0.2.1 +192.0.2.1  \(new\)$' "$T/list"
    grep -qP '^192.0.2.2\t192.0.2.2 +web  \(new\)$' "$T/list"
    grep -qP '^192.0.2.3\t192.0.2.3 +192.0.2.3  \(new\)$' "$T/list"
    grep -q -- '--tab-title 192.0.2.1 --title 192.0.2.1 --env SSHL_HOST=192.0.2.1 sshl-pane.sh shell 192.0.2.1$' "$T/kitten.log"
    [[ ! -e "$T/ran" ]]
}

@test "a scanned host can name only itself" {
    printf '192.0.2.9\tnas\n' > "$CACHE"
    found 192.0.2.1
    stub ssh 'printf "SSHL_NAME=web=\nSSHL_NAME=192.0.2.9\tevil=\n"'
    stub fzf 'cat > "$T/list"; printf "192.0.2.1\tx\n192.0.2.9\tx\n"'
    stub kitten 'case "$2" in ls) exit 1 ;; launch) echo 7 ;; esac'
    "$SRC/sshl-hosts.sh" scan
    [[ "$(cat "$CACHE")" == $'192.0.2.9\tnas\n192.0.2.1\tweb' ]]
}

@test "logins that nobody watches ask nothing, and no login shares a connection" {
    found 192.0.2.1
    "$SRC/sshl-hosts.sh" scan
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    [[ "$(grep -v '^-G' "$T/ssh.log" | grep -- '-o BatchMode=yes' | grep -c -- '-o ControlPath=none -o RemoteCommand=none')" == 2 ]]
    : > "$T/ssh.log"
    for pane in shell command; do run "$SRC/sshl-pane.sh" "$pane" 192.0.2.1 </dev/null; done
    [[ "$(grep -c -- '-o ControlPath=none -o RemoteCommand=none' "$T/ssh.log")" == 2 ]]
    refute grep -q BatchMode "$T/ssh.log"
}

@test "a scan accepts new host keys, unless your ssh config has a rule for them" {
    found 192.0.2.1
    stub ssh '[[ "$1" != -G ]] || echo stricthostkeychecking true'
    "$SRC/sshl-hosts.sh" scan
    refute grep -q StrictHostKeyChecking "$T/ssh.log"
    stub ssh '[[ "$1" != -G ]] || echo stricthostkeychecking ask'
    "$SRC/sshl-hosts.sh" scan
    grep -q 'StrictHostKeyChecking=accept-new' "$T/ssh.log"
}

@test "what a pane does next, for every combination of facts (AC6, AC7, AC8, w10)" {
    source "$SRC/sshl-lib.sh"
    # kind, status, logged in, reached before, known to run commands, ssh's words, state
    rows=(
        'custom  *    *     *     *     *       ended'
        '[tpc][!u]* * false false *     *       unreachable'
        '[tpc][!u]* * false true  *     refused unreachable'
        '[tpc][!u]* * false true  *     none    lost'
        '[tpc][!u]* * false true  *     network lost'
        'tmux    42   true  *     *     *       no_tmux'
        'tmux    43   true  *     *     *       tmux_failed'
        'tmux    44   true  *     *     *       closed'
        'tmux    45   true  *     *     *       lost'
        'tmux    0    true  *     true  *       lost'
        'tmux    1    true  *     true  *       lost'
        'tmux    130  true  *     true  *       lost'
        'tmux    255  true  *     true  *       lost'
        'tmux    0    true  *     false *       no_tmux'
        'tmux    1    true  *     false *       no_tmux'
        'tmux    130  true  *     false *       no_tmux'
        'tmux    255  true  *     false *       no_tmux'
        'plain   255  true  *     *     *       lost_plain'
        'plain   [!2]* true *     *     *       closed'
        'command 255  true  *     true  *       lost'
        'command 255  true  *     false *       ended'
        'command [!2]* true *     *     *       ended'
    )
    began=$'debug1: SSH2_MSG_SERVICE_ACCEPT received\n'
    declare -A words=([none]="" [refused]="${began}root@192.0.2.1: Permission denied (publickey)."
                      [network]="ssh: connect to host 192.0.2.1 port 22: No route to host")
    for facts in {tmux,plain,command,custom}" "{0,1,42,43,44,45,130,255}" "{true,false}" "{true,false}" "{true,false}" "{none,refused,network}; do
        read -r kind status login reached known said <<< "$facts"
        matches=0
        for row in "${rows[@]}"; do
            read -ra want <<< "$row"
            # shellcheck disable=SC2053  # the rows are patterns
            if [[ "$kind" == ${want[0]} && "$status" == ${want[1]} && "$login" == ${want[2]} &&
                  "$reached" == ${want[3]} && "$known" == ${want[4]} && "$said" == ${want[5]} ]]; then
                matches=$(( matches + 1 )) expected="${want[6]}"
            fi
        done
        pane_state "$kind" "$status" "$login" "$reached" "$known" "" "${words[$said]}"
        [[ "$matches $state" == "1 $expected" ]] || { echo "$facts: $state, $matches rows, last $expected"; false; }
    done
}

# Reads "<screen> # <log>" lines, with | for a line break and LOGIN for the sign that the login had begun.
all_are() {
    local line text
    while IFS= read -r line; do
        for text in "$line" "${line//|/$'\r'|}"; do
            text="${text//LOGIN/debug1: SSH2_MSG_SERVICE_ACCEPT received}"
            text="${text//|/$'\n'}"
            pane_state tmux 255 false true false "${text%% # *}" "${text#* # }"
            # shellcheck disable=SC2031  # nothing here runs in a subshell
            [[ "$state" == "$1" ]] || { echo "$state: $line"; return 1; }
        done
    done
}

# What OpenSSH 8.4, 9.2, 9.6 and 10.0 say. They differ only in what a jump host says.
@test "a refused login is told from a connection that is lost (AC7, AC8)" {
    source "$SRC/sshl-lib.sh"
    all_are unreachable <<'M'
 # LOGIN|root@192.0.2.1: Permission denied (publickey).
 # LOGIN|Received disconnect from 192.0.2.1 port 22:2: Too many authentication failures|Disconnected from 192.0.2.1 port 22
 # LOGIN|Received disconnect from 192.0.2.1 port 22:14: No supported authentication methods available|Disconnected from 192.0.2.1 port 22
 # Host key verification failed.
Your account has expired; please contact your system administrator.| # LOGIN|Connection closed by 192.0.2.1 port 22
A banner without a line break # LOGIN|Connection closed by 192.0.2.1 port 22
 # LOGIN|Connection closed by UNKNOWN port 65535
Your account has expired; please contact your system administrator.|Connection closed by 192.0.2.7 port 22| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
A banner without a line breakConnection closed by 192.0.2.7 port 22| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
root@192.0.2.7: Permission denied (publickey).| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
Host key verification failed.| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
M
    all_are lost <<'M'
 # 
 # ssh: connect to host 192.0.2.1 port 22: No route to host
 # ssh: Could not resolve hostname pve01: Name or service not known
 # Connection timed out during banner exchange|Connection to 192.0.2.1 port 22 timed out
 # kex_exchange_identification: Connection closed by remote host|Connection closed by 192.0.2.1 port 22
 # Connection closed by 192.0.2.1 port 22
 # LOGIN|Connection reset by 192.0.2.1 port 22
Access is denied to strangers. Authentication is logged.| # ssh: connect to host 192.0.2.1 port 22: Connection refused
System is booting up. Unprivileged users are not permitted to log in yet. Please come back later.| # LOGIN|Connection closed by 192.0.2.1 port 22
System is booting up. Unprivileged users are not permitted to log in yet. Please come back later.|Connection closed by 192.0.2.7 port 22| # Connection closed by UNKNOWN port 65535
ssh: Could not resolve hostname jump: Name or service not known| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
kex_exchange_identification: Connection closed by remote host|Connection closed by 192.0.2.7 port 22| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
ssh: connect to host 192.0.2.7 port 22: Connection refused|Connection closed by UNKNOWN port 65535| # Connection closed by UNKNOWN port 65535
channel 0: open failed: connect failed: No route to host|stdio forwarding failed| # kex_exchange_identification: Connection closed by remote host|Connection closed by UNKNOWN port 65535
M
}

@test "a script reaches the host's sh unchanged, whatever its characters" {
    source "$SRC/sshl-lib.sh"
    script=$'printf "%s|" "$1" \'a  b! é\' "\\\\n" "\\0101" \\\n  `echo 50%`; echo "\x24{x:-~}"'
    [[ "$(bash -c "$(for_any_shell "$script" 'an argument')")" == "$(bash -c "$script" _ 'an argument')" ]]
    [[ "$(for_any_shell "$script")" != *$'\n'* && "$(for_any_shell "$script")" != *'!'* ]]
}

@test "a second sshl also hides and shows the window on Wayland, and only there (w20)" {
    # A hide that fails halfway must not leave the window hidden.
    stub kitten '[[ "$*" != *=hide ]]'
    actions() { sed -nE 's/.* (focus-window|resize-os-window --action=.*)$/\1/p' "$T/kitten.log" | tr '\n' ' '; }
    for display in "" wayland-0; do
        rm -f "$T/kitten.log"
        [[ "$(WAYLAND_DISPLAY="$display" "$SRC/sshl")" == 'sshl is already open. Switched to its window.' ]]
        [[ "$(actions)" == "focus-window ${display:+resize-os-window --action=hide resize-os-window --action=show }" ]]
    done
}

@test "a second list brings up the open one instead" {
    echo 192.0.2.1 > "$CACHE"
    stub nmap 'touch "$T/scanning"; sleep 1'
    stub kitten ':'
    "$SRC/sshl-hosts.sh" scan &
    until [[ -e "$T/scanning" ]]; do sleep 0.02; done
    "$SRC/sshl-hosts.sh" scan
    grep -q '^@ focus-tab' "$T/kitten.log"
    [[ "$(wc -l < "$T/nmap.log")" == 1 ]]
    wait
}

@test "Ctrl+Shift+R asks for one new connection, not for a loop" {
    stub ssh '[[ "$(wc -l < "$T/ssh.log")" != 1 ]] || sleep 5; exit 255'
    # Its terminal and its process group are its own, as in kitty.
    timeout 4 script -qec "'$SRC/sshl-pane.sh' shell 192.0.2.1" /dev/null </dev/null >"$T/out" 3>&- &
    until grep -q . "$T/ssh.log" 2>/dev/null; do sleep 0.02; done
    pane="$(grep -oP 'USR1 \K[0-9]+' "$T/ssh.log")"
    kill -USR2 "$pane"
    for _ in {1..60}; do ! grep -q 'Press Enter to try again' "$T/out" || break; sleep 0.05; done
    [[ "$(wc -l < "$T/ssh.log")" == 2 ]] || { cat "$T/ssh.log"; false; }
    kill "$pane"
}

@test "a tab dragged while the list was open keeps its new place, and an added host stays (AC13)" {
    printf '192.0.2.1\tone\n192.0.2.2\ttwo\n' > "$CACHE"
    stub fzf 'printf "192.0.2.2\ttwo\n192.0.2.3\tthree\n192.0.2.1\tone\n" > "$SSHL_DIR_OVERRIDE/ips.cache"
        printf "192.0.2.1\tx\n192.0.2.2\tx\n"'
    stub kitten ':'
    "$SRC/sshl-hosts.sh" scan
    [[ "$(cut -f2 "$CACHE" | tr '\n' ' ')" == 'two three one ' ]]
}

@test "the session file holds only addresses and plain names (AC17)" {
    printf '192.0.2.1\tx\\nlaunch touch\n192.0.2.2\tweb\n' > "$CACHE"
    "$SRC/sshl"
    [[ "$(stat -c %a "$T/state/sshl")" == 700 ]]
    grep '^new_tab' "$T/state/sshl/hosts.kitty-session" | tr '\n' ' ' | grep -qx 'new_tab 192.0.2.1 new_tab web '
}

@test "your own left_cmd runs as written, without tmux and without a mark (AC18)" {
    cat >> "$CONFIG" <<'C'
host.192.0.2.1.left_cmd=printf '%s|' "{user} {ip}" 'a  b' $((40+2)); ssh -p 2222 {user}@{ip}
C
    run "$SRC/sshl-pane.sh" shell 192.0.2.1 </dev/null
    [[ "$output" == *'root 192.0.2.1|a  b|42|'* ]]
    [[ "$(cat "$T/ssh.log")" == '-p 2222 root@192.0.2.1' ]]
    [[ ! -e "$T/kitten.log" ]]

    # The same for every host, except for the line that the old config.example had.
    echo 'left_cmd=mosh {user}@{ip}' >> "$CONFIG"
    stub mosh 'exit 0'
    run "$SRC/sshl-pane.sh" shell 192.0.2.2 </dev/null
    [[ "$(cat "$T/mosh.log")" == 'root@192.0.2.2' ]]

    # That line for one host is a choice, so it is not replaced by tmux either.
    echo 'host.192.0.2.3.left_cmd=ssh {user}@{ip}' >> "$CONFIG"
    run "$SRC/sshl-pane.sh" shell 192.0.2.3 </dev/null
    [[ "$(tail -n 1 "$T/ssh.log")" == 'root@192.0.2.3' && ! -e "$T/kitten.log" ]]
}

@test "a pane that gets several hangups still ends its updates check (AC23)" {
    # The login works, and the check hangs on the host.
    stub ssh 'case "$*" in
        *BatchMode*) echo $$ >> "$T/check.pid" ;;
        *) kill -USR1 "$(grep -oP "kill -USR1 \K[0-9]+" <<< "$*")" ;;
    esac
    exec sleep 30'
    for i in {1..8}; do
        "$SRC/sshl-pane.sh" shell 192.0.2.1 </dev/null >/dev/null 2>&1 &
        pane=$!
        for _ in {1..500}; do (( $(wc -l < <(cat "$T/check.pid" 2>/dev/null)) < i )) || break; sleep 0.01; done
        for _ in {1..5}; do kill -HUP "$pane" 2>/dev/null || break; done
        wait "$pane" || true
    done
    [[ "$(wc -l < "$T/check.pid")" == 8 ]]
    # One that has ended but still waits to be collected, state Z, is gone too.
    left() { ps -o stat= -p "$(paste -sd, "$T/check.pid")" | grep -q '^[^Z]'; }
    for _ in {1..20}; do left || break; sleep 0.05; done
    refute left
}

@test "a host whose tmux does not start is noticed, however soon the login ends (w3, w4)" {
    for answer in 42 43; do
        # As a fast host does it: the answer comes right after the login.
        stub ssh '[[ "$*" == *"exec sh -c"* && "$*" != *BatchMode* ]] || exit 255
            [[ "$*" =~ "kill -USR1 "([0-9]+) ]]
            kill -USR1 "${BASH_REMATCH[1]}"
            exit '"$answer"
        for _ in {1..15}; do
            run "$SRC/sshl-pane.sh" shell 192.0.2.1 </dev/null
            if (( answer == 42 )); then text='is not installed on'; else text='did not start, so this is'; fi
            [[ "$output" == *"$text"* ]] || { echo "$answer: $output"; false; }
        done
    done
}

@test "a config, hosts and ignored hosts of the old version keep working (AC19, w22)" {
    cat > "$CONFIG" <<'C'
subnet=10.1.0.0/16
session_name=homelab
terminal=konsole
default_user=admin
left_cmd=ssh {user}@{ip}
right_cmd=ssh -t {user}@{ip} htop
layout=main-horizontal
host.10.1.0.5.user=bob
host.10.1.0.5.name=web
C
    printf '10.1.0.9\tnas\n10.1.0.5\told-name\n10.1.0.7\t\n' > "$CACHE"
    printf '10.1.0.8\tprinter\n' > "$IGNORED"
    files > "$T/before"
    run "$SRC/sshl"
    [[ "$status" -eq 0 && "$output" == "Note: line 2 of $CONFIG: 'session_name' is no longer used. You can delete the line.
Note: line 3 of $CONFIG: 'terminal' is no longer used. You can delete the line." ]]
    grep -F "$T/data" < <(files) | cmp - "$T/before"
    [[ "$(grep '^new_tab' "$T/state/sshl/hosts.kitty-session" | tr '\n' ' ')" == 'new_tab nas new_tab web new_tab 10.1.0.7 ' ]]
    grep -q 'enabled_layouts=vertical,stack' "$T/kitty.log"

    # Left out of the example, because the old version does not know these words for it.
    refute grep -q '^layout' "$SRC/config.example"

    # Still the default shell, in tmux, and ssh reads your own ~/.ssh/config.
    run "$SRC/sshl-pane.sh" shell 10.1.0.5 </dev/null
    grep -q -- '-t bob@10.1.0.5 exec sh -c' "$T/ssh.log"
    refute grep -qE -- '(^| )-F|IdentityFile' "$T/ssh.log"
    run "$SRC/sshl-pane.sh" command 10.1.0.9 </dev/null
    grep -q -- '-t admin@10.1.0.9 htop$' "$T/ssh.log"
}

@test "a cancelled list changes nothing and leaves no files (AC22)" {
    printf '192.0.2.1\tone\n' > "$CACHE"
    printf '192.0.2.8\teight\n' > "$IGNORED"
    found 192.0.2.1 192.0.2.2
    files > "$T/before"
    "$SRC/sshl-hosts.sh" scan
    "$SRC/sshl-hosts.sh" ignored
    [[ "$(wc -l < "$T/fzf.log")" -ge 2 ]]
    files | cmp - "$T/before"
    [[ ! -e "$T/kitten.log" ]]

    rm "$CACHE"
    files > "$T/before"
    "$SRC/sshl"
    files | cmp - "$T/before"
    [[ ! -e "$T/state/sshl/hosts.kitty-session" ]]
}

@test "a scan whose tab is closed part way ends nmap and leaves no files (AC22)" {
    stub nmap 'echo $$ > "$T/nmap.pid"; exec sleep 1000'
    files > "$T/before"
    # As kitty does it: the tab's terminal goes away.
    python3 - "$SRC/sshl-hosts.sh" <<'P'
import os, pty, sys, time
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], [sys.argv[1], 'scan'])
end = time.time() + 1.8
while not os.path.exists(os.environ['T'] + '/nmap.pid') and time.time() < end:
    time.sleep(0.02)
os.close(fd)
os.waitpid(pid, 0)
P
    for _ in {1..40}; do kill -0 "$(cat "$T/nmap.pid")" 2>/dev/null || break; sleep 0.05; done
    refute kill -0 "$(cat "$T/nmap.pid")"
    files | cmp - "$T/before"
}

@test "sshl --rebuild is gone (AC25, w32)" {
    run "$SRC/sshl" --rebuild
    [[ "$status" -ne 0 && "$output" == 'Unknown argument: --rebuild. sshl takes none. See sshl --help.' ]]
    [[ ! -e "$T/kitty.log" ]]
    run "$SRC/sshl" --help
    [[ "$status" -eq 0 && "$output" != *rebuild* ]]
}

@test "mistakes in the config name the line (w23, w24, w25, w33)" {
    config_fails_with 'colour=red' "Error: line 2 of $CONFIG: unknown key 'colour'. Check the spelling, or delete the line."
    config_fails_with 'layuot' "Error: line 2 of $CONFIG: unknown key 'layuot'. Check the spelling, or delete the line."
    for bad in '-iL /etc/passwd' 10.1.0.0/33 10.1.0 10.1.0.300 10.1.9-3.1; do
        config_fails_with "subnet=$bad" "Error: line 2 of $CONFIG: subnet '$bad' is not an address, an address/prefix such as 10.1.0.0/16, or an octet range such as 10.1.0-3.1-254."
    done
    config_fails_with 'host.10.1.0.name=web' "Error: line 2 of $CONFIG: '10.1.0' is not a valid address. Fix or delete the line."
    config_fails_with "host.10.1.0.1.name=it's" "Error: line 2 of $CONFIG: 'it's' is not a valid name. Fix or delete the line."
    config_fails_with 'default_user=-oProxyCommand=id' "Error: line 2 of $CONFIG: '-oProxyCommand=id' is not a valid name. Fix or delete the line."
    config_fails_with 'layout=diagonal' "Error: line 2 of $CONFIG: 'diagonal' is not a valid layout. Fix or delete the line."
}

@test "a config that cannot be created says what to check (w34)" {
    rm -r "$T/data"
    run "$SRC/sshl"
    [[ "$status" -ne 0 && "$output" == *"Error: could not create $CONFIG. Check its folder's permissions and the free disk space." ]]
}

# Runs a script on a terminal that is then closed: bash shows a prompt only there.
on_terminal() { run timeout 5 script -qec "'$SRC/$1' ${*:2}" /dev/null </dev/null; }

@test "a pane whose config has a mistake waits for Enter (w28)" {
    echo 'colour=red' >> "$CONFIG"
    on_terminal sshl-pane.sh shell 192.0.2.1
    [[ "$output" == *"unknown key 'colour'"*'Press Enter to try again.'* ]]
    [[ ! -e "$T/ssh.log" ]]
}

@test "a scan that fails gives the reason and waits for Enter (w27, w30, w31)" {
    stub nmap 'echo "no route" >&2; exit 1'
    on_terminal sshl-hosts.sh scan
    [[ "$output" == *'Scanning 192.0.2.0/24 for hosts...'*'no route'*'Error: nmap could not scan 192.0.2.0/24. Its message is above.'*'Press Enter to close.'* ]]
    [[ ! -e "$T/fzf.log" ]]
}

@test "an fzf that is too old leaves its message on the screen" {
    echo 192.0.2.1 | tee "$CACHE" > "$IGNORED"
    stub fzf 'echo "unsupported key: load" >&2; exit 2'
    for list in scan ignored; do
        on_terminal sshl-hosts.sh "$list"
        [[ "$output" == *'unsupported key: load'*'Press Enter to close.'* ]] || { echo "$output"; false; }
    done
}

@test "a list of ignored hosts with nothing in it says so (w29)" {
    run "$SRC/sshl-hosts.sh" ignored </dev/null
    [[ "$output" == 'No ignored hosts.' && ! -e "$T/fzf.log" ]]
}

@test "a saved host that is not an address is skipped with a warning, a repeated one is read once (w26)" {
    printf '192.0.2.1\tone\nweb\n192.0.2.1\tagain\n' > "$CACHE"
    source "$SRC/sshl-lib.sh"
    read_hosts 2> "$T/err"
    [[ "$(cat "$T/err")" == "Warning: skipping line 2 of $CACHE: not an IP address. Delete that line to stop this warning." ]]
    [[ "${ips[*]}" == 192.0.2.1 ]]
}

@test "a first scan that finds nothing says which line to check (w16)" {
    run "$SRC/sshl"
    [[ "$status" -ne 0 && "$output" == *"No hosts answered on port 22 in 192.0.2.0/24. Check the subnet= line in $CONFIG." ]]
}

@test "a host list that cannot be saved changes neither file (w18)" {
    printf '192.0.2.1\tone\n192.0.2.2\ttwo\n' > "$CACHE"
    # A folder where the new file belongs fails for root too.
    mkdir "$IGNORED.tmp"
    stub fzf 'printf "192.0.2.1\tx\n"'
    cp "$CACHE" "$T/before"
    run "$SRC/sshl-hosts.sh" scan </dev/null
    [[ "$status" -ne 0 && "$output" == *"Could not save $IGNORED, so nothing was changed. Check its permissions and the free disk space, then try again."* ]]
    cmp "$CACHE" "$T/before"
    [[ ! -e "$IGNORED" && ! -e "$CACHE.tmp" && ! -e "$T/kitten.log" ]]
}

@test "a missing, old or broken kitty is reported (w19, w21)" {
    echo 192.0.2.1 > "$CACHE"
    stub kitty 'echo "kitty 0.50.2 created by Kovid Goyal"'
    run "$SRC/sshl"
    [[ "$status" -ne 0 && "$output" == 'Error: sshl needs kitty 0.51 or newer, and found 0.50.2. Install it from https://sw.kovidgoyal.net/kitty/binary/, then run sshl again.' ]]
    stub kitty 'exit 127'
    run "$SRC/sshl"
    [[ "$status" -ne 0 && "$output" == 'Error: sshl needs kitty 0.51 or newer, and found none. Install it from https://sw.kovidgoyal.net/kitty/binary/, then run sshl again.' ]]
    stub kitty '[[ "$1" == --version ]] && echo "kitty 0.100.0" || { echo no display >&2; exit 3; }'
    run "$SRC/sshl"
    [[ "$status" -ne 0 && "$output" == "Error: kitty stopped with status 3. Its output is in $T/state/sshl/kitty.log." ]]
    [[ "$(cat "$T/state/sshl/kitty.log")" == 'no display' ]]
}

@test "the updates count is fetched once a day and shown in the line above the shell" {
    stub ssh 'echo "a banner"; echo SSHL_UPDATES=7'
    stub kitten ':'
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    [[ "$(wc -l < <(grep -c . "$T/ssh.log"))" == 1 && "$(grep -c '^-n' "$T/ssh.log")" == 1 ]]
    [[ "$(grep -c 'web · 7 updates$' "$T/kitten.log")" == 2 ]]
    touch -d '25 hours ago' "$T/state/sshl/updates/192.0.2.1"
    stub ssh 'echo SSHL_UPDATES=1'
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    tail -n 1 "$T/kitten.log" | grep -q 'web · 1 update$'
}

@test "one updates check at a time runs for a host, however often the pane reconnects" {
    stub ssh 'for _ in {1..50}; do [[ -e "$T/go" ]] || sleep 0.1; done; echo SSHL_UPDATES=7'
    "$SRC/sshl-updates.sh" root@192.0.2.1 web 3>&- &
    until [[ -e "$T/ssh.log" ]]; do sleep 0.02; done
    timeout 5 "$SRC/sshl-updates.sh" root@192.0.2.1 web
    touch "$T/go"
    wait
    [[ "$(grep -c '^-n' "$T/ssh.log")" == 1 && "$(cat "$T/state/sshl/updates/192.0.2.1")" == 7 ]]
}

@test "the updates count is the number of packages that apt lists" {
    # The host's side runs here, with an apt of its own.
    stub ssh 'exec sh -c "${!#}"'
    stub id 'echo 0'
    stub apt-get ':'
    stub apt 'printf "Listing...\nhtop/stable 3.2 amd64 [upgradable from: 3.1]\ntmux/stable 3.3 amd64 [upgradable from: 3.2]\n"'
    stub kitten ':'
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    grep -q '^update' "$T/apt-get.log"
    grep -q 'web · 2 updates$' "$T/kitten.log"
}

@test "a refused login of the updates check is not repeated that day (AC8)" {
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    "$SRC/sshl-updates.sh" root@192.0.2.1 web
    [[ "$(wc -l < "$T/ssh.log")" == 1 && ! -e "$T/kitten.log" ]]
}

@test "moved tabs change places, and hosts without a tab keep theirs (AC13)" {
    printf '192.0.2.1\tone\n192.0.2.2\ttwo\n192.0.2.3\tthree\n192.0.2.4\tfour\n' > "$CACHE"
    save_order() {
        SSHL_CACHE="$CACHE" SSHL_LOCK="$T/lock" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$T/py:$SRC/kitty" python3 -c "$1"
    }
    mkdir -p "$T/py/kitty"
    echo 'class Window: pass' > "$T/py/kitty/window.py"
    echo 'add_timer = None' > "$T/py/kitty/fast_data_types.py"
    save_order 'import watcher; watcher.save(["192.0.2.4", "192.0.2.1", "192.0.2.3"])'
    [[ "$(cut -f2 "$CACHE" | tr '\n' ' ')" == 'four two one three ' ]]
}
