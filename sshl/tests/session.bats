#!/usr/bin/env bats

# End-to-end: these run the real sshl against a real Zellij in a headless
# terminal, each test with its own Zellij server. They skip without Zellij 0.46.

load test_helper

three_hosts() {
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02' $'192.0.2.3\tfake-host-03'
}

start_sshl() {
    "$SSHL_SRC/sshl" "$@" > "$TEST_TMP/sshl.out" 2>&1
}

tab_count_is() { [ "$(live_tab_ids | wc -l)" -eq "$1" ]; }
watcher_running() { pgrep -f "sshl-watch.sh $session_name\$" >/dev/null; }
no_watcher() { ! pgrep -f "sshl-watch.sh $session_name\$" >/dev/null && ! pgrep -f "zellij --session $session_name events" >/dev/null; }
cache_order_is() { [ "$(cache_order)" = "$1" ]; }

held_count_is() { [ "$(pane_states | grep -c ' True True$')" -eq "$1" ]; }

# id exited is_held for each terminal pane but the bar's, from list-panes.
pane_states() {
    zj action list-panes --all --json | python3 -c '
import json, sys
for p in json.load(sys.stdin):
    if not p.get("is_plugin") and "bar-row.sh" not in (p.get("terminal_command") or ""):
        print(p["id"], p.get("tab_name"), p.get("exited"), p.get("is_held"))'
}

@test "sshl: builds one tab per cached host, in cache order" {
    needs_zellij
    three_hosts
    start_sshl
    session_exists
    [ "$(live_tab_names)" = "fake-host-01 fake-host-02 fake-host-03 " ]
    [ "$(host_tabs | cut -f3 | tr '\n' ' ')" = "192.0.2.1 192.0.2.2 192.0.2.3 " ]
    wait_for 5 watcher_running
}

@test "sshl: a second run attaches to the same session with no second set of tabs (AC7)" {
    needs_zellij
    three_hosts
    start_sshl
    start_sshl
    grep -q "Reusing existing session 'test-homelab'" "$TEST_TMP/sshl.out"
    sleep 1
    tab_count_is 3
    [ "$(grep -c ' attach test-homelab' "$TERM_LOG")" -eq 1 ]
    [ "$(pgrep -fc "sshl-watch.sh $session_name\$")" -le 2 ]
}

@test "sshl: a moved tab is saved at once and kept by --rebuild (AC5)" {
    needs_zellij
    three_hosts
    export SSHL_WATCH_POLL_OVERRIDE=1
    start_sshl
    wait_for 5 watcher_running
    sleep 0.5
    zj action go-to-tab 3
    zj action move-tab left
    wait_for 5 cache_order_is "192.0.2.1 192.0.2.3 192.0.2.2 "
    start_sshl --rebuild
    [ "$(live_tab_names)" = "fake-host-01 fake-host-03 fake-host-02 " ]
}

@test "sshl: the watcher ends with the session and leaves no process (AC6)" {
    needs_zellij
    three_hosts
    export SSHL_WATCH_POLL_OVERRIDE=1
    start_sshl
    wait_for 5 watcher_running
    zellij kill-session "$session_name"
    wait_for 5 no_watcher
}

@test "sshl: an exited pane stays, and Enter reconnects it (AC8)" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    sed -i '/^left_cmd=/d; /^right_cmd=/d' "$SSHL_DIR_OVERRIDE/config"
    add_config "left_cmd=sh -c 'sleep 0.5; exit 0'" "right_cmd=sh -c 'sleep 0.5; exit 3'"
    start_sshl
    wait_for 10 held_count_is 2
    right="$(pane_states | awk 'NR == 2 {print $1}')"
    zj action send-keys -p "terminal_$right" Enter
    wait_for 2 eval "pane_states | grep -q '^$right fake-host-01 False False\$'"
    wait_for 5 held_count_is 2
}

@test "a tab whose panes have both exited still belongs to its host" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    add_config "host.192.0.2.2.left_cmd=sh -c 'sleep 0.3; exit 255'" "host.192.0.2.2.right_cmd=sh -c 'sleep 0.3; exit 255'"
    start_sshl
    wait_for 10 held_count_is 2
    [ "$(host_tabs | cut -f3 | tr '\n' ' ')" = "192.0.2.1 192.0.2.2 " ]
}

@test "a pane command with an assignment or a second command runs whole (no exec)" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    add_config "host.192.0.2.1.left_cmd=FOO=bar sh -c 'echo \"\$FOO\" > \"$TEST_TMP/foo\"'; touch \"$TEST_TMP/second\"; sleep 300"
    start_sshl
    wait_for 5 test -e "$TEST_TMP/second"
    [ "$(cat "$TEST_TMP/foo")" = "bar" ]
}

@test "a reused tab id never points a host at someone else's tab" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02' $'192.0.2.3\tfake-host-03'
    start_sshl
    wait_for 5 watcher_running
    old_id="$(tab_id_for_ip 192.0.2.3)"
    zj action close-tab-by-id "$old_id"
    wait_for 5 tab_count_is 2
    zj action new-tab --name mine >/dev/null
    wait_for 5 tab_count_is 3
    [ -z "$(tab_id_for_ip 192.0.2.3)" ]
    zj action go-to-tab 3
    zj action move-tab left
    wait_for 5 cache_order_is "192.0.2.1 192.0.2.2 192.0.2.3 "
}

@test "sshl: a command with quotes and braces builds one tab with its own panes (AC1)" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    add_config "host.192.0.2.1.left_cmd=sh -c 'echo \"} pane {\"; sleep 300'"
    start_sshl
    tab_count_is 1
    [ "$(pane_states | wc -l)" -eq 2 ]
}

@test "sshl: a host named in the config keeps its name (AC13)" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    add_config "host.192.0.2.1.name=named-box"
    start_sshl
    [ "$(live_tab_names)" = "named-box " ]
}

@test "sshl: --rebuild with an empty cache says so (AC13)" {
    needs_zellij
    run "$SSHL_SRC/sshl" --rebuild
    [ "$status" -eq 1 ]
    [ "$output" = "Error: no cache to rebuild from. Run sshl with no args to bootstrap." ]
}

@test "sshl: terminal= with arguments and terminal_exec= empty opens the session (AC11)" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    sed -i '/^terminal=/d' "$SSHL_DIR_OVERRIDE/config"
    add_config "terminal=fake-term --profile lab" "terminal_exec="
    start_sshl
    session_exists
    [[ "$(head -n1 "$TERM_LOG")" == "--profile lab env ZELLIJ_CONFIG_DIR=$SSHL_STATE_OVERRIDE "* ]]
}

@test "sshl: the terminal's command line has no --config for a KDE terminal to take as its own" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    start_sshl
    "$SSHL_SRC/sshl" >/dev/null
    terminal_calls() { [ "$(grep -c . "$TERM_LOG")" -eq "$1" ]; }
    wait_for 5 terminal_calls 2
    [ "$(grep -c -- '--config' "$TERM_LOG")" -eq 0 ]
}

@test "sshl: a terminal that fails at once prints w9" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    stub_cmd bad-term 'echo boom >&2; exit 2'
    sed -i '/^terminal=/d' "$SSHL_DIR_OVERRIDE/config"
    add_config "terminal=bad-term --flag"
    run "$SSHL_SRC/sshl"
    [ "$status" -eq 1 ]
    [ "$output" = "Error: the terminal command 'bad-term --flag' exited with status 2. Its output is in $SSHL_STATE_OVERRIDE/terminal.log. Check the terminal= line in $SSHL_DIR_OVERRIDE/config." ]
    [ "$(cat "$SSHL_STATE_OVERRIDE/terminal.log")" = "boom" ]
}

@test "sshl: run inside the sshl session prints w10 and changes nothing" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    ZELLIJ_SESSION_NAME=test-homelab run "$SSHL_SRC/sshl"
    [ "$status" -eq 0 ]
    [ "$output" = "You are already inside the sshl session 'test-homelab'. Open a new terminal to start another view." ]
    [ ! -e "$TERM_LOG" ]
}

@test "sshl: its keys come from its own config file, and the user's is untouched (AC14)" {
    needs_zellij
    export XDG_CONFIG_HOME="$TEST_TMP/user-config"
    mkdir -p "$XDG_CONFIG_HOME/zellij"
    printf 'show_startup_tips false\n' > "$XDG_CONFIG_HOME/zellij/config.kdl"
    before="$(cat "$XDG_CONFIG_HOME/zellij/config.kdl")"
    seed_cache $'192.0.2.1\tfake-host-01'
    start_sshl
    grep -q -- "ZELLIJ_CONFIG_FILE=$SSHL_STATE_OVERRIDE/config.kdl" "$TERM_LOG"
    [ "$(cat "$XDG_CONFIG_HOME/zellij/config.kdl")" = "$before" ]
    [ "$(ls "$XDG_CONFIG_HOME/zellij")" = "config.kdl" ]
}

@test "sshl: run from inside another Zellij session builds its own session, not tabs there (AC14)" {
    needs_zellij
    zellij attach --create-background mine
    wait_for 5 eval '[ "$(zellij --session mine action list-tabs 2>/dev/null | wc -l)" -ge 2 ]'
    mine_tabs="$(zellij --session mine action list-tabs | wc -l)"
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    ZELLIJ=0 ZELLIJ_SESSION_NAME=mine start_sshl
    [ "$(live_tab_names)" = "fake-host-01 fake-host-02 " ]
    [ "$(zellij --session mine action list-tabs | wc -l)" -eq "$mine_tabs" ]
}

@test "add_host_tab and close_host_tab change one tab each" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    read_cache
    cached_name[192.0.2.9]="new-box"
    add_host_tab 192.0.2.9
    [ "$(live_tab_names)" = "fake-host-01 fake-host-02 new-box " ]
    close_host_tab 192.0.2.2
    wait_for 5 tab_count_is 2
    [ "$(live_tab_names)" = "fake-host-01 new-box " ]
    [ "$(host_tabs | cut -f3 | tr '\n' ' ')" = "192.0.2.1 192.0.2.9 " ]
}

@test "each tab's status bar names its own host" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    for ip in 192.0.2.1 192.0.2.2; do
        [ "$(grep -c "args \"$SSHL_SRC/bar-row.sh\" \"$ip\"" "$SSHL_STATE_OVERRIDE/layout.kdl")" -eq 1 ]
    done
    "$SSHL_SRC/host-info.sh" --tab 192.0.2.2 | grep -q "fake-host-02"
    read_cache
    add_host_tab 192.0.2.9
    grep -q "args \"$SSHL_SRC/bar-row.sh\" \"192.0.2.9\"" "$SSHL_STATE_OVERRIDE/tab-192.0.2.9.kdl"
}

@test "the bar counts the session's hosts, dead panes and clients" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    [ "$(grep -c "command_hosts_command *\"$SSHL_SRC/host-info.sh --hosts test-homelab\"" "$SSHL_STATE_OVERRIDE/layout.kdl")" -eq 2 ]
    [ "$("$SSHL_SRC/host-info.sh" --hosts test-homelab)" = "2 hosts" ]
    [[ "$("$SSHL_SRC/host-info.sh" --health test-homelab)" =~ ^"dead 0 · clients "[1-9]$ ]]
    read_cache
    add_host_tab 192.0.2.9
    # Hold the count lock, so a bar's own recount cannot replace these numbers.
    exec 9> "$SSHL_STATE_OVERRIDE/bar-stats-test-homelab.lock"
    flock 9
    printf '7\t0\t1\n' > "$SSHL_STATE_OVERRIDE/bar-stats-test-homelab"
    [ "$("$SSHL_SRC/host-info.sh" --hosts test-homelab)" = "7 hosts" ]
    exec 9>&-
    touch -d @0 "$SSHL_STATE_OVERRIDE/bar-stats-test-homelab"
    # A bar may be counting already, and then this call reads the old numbers.
    wait_for 5 eval '[ "$("$SSHL_SRC/host-info.sh" --hosts test-homelab)" = "3 hosts" ]'
}

@test "Ctrl+b r refreshes the host of the tab holding its pane, not the active tab" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    grep -q 'bind "r" .*"-f" "--pane"' "$SSHL_STATE_OVERRIDE/config.kdl"
    zj action go-to-tab 2
    ZELLIJ_SESSION_NAME=test-homelab ZELLIJ_PANE_ID=0 run "$SSHL_SRC/host-info.sh" -f --pane
    [[ "$output" == fake-host-01* ]]
    wait_for 5 eval 'grep -q "192.0.2.1" "$SSH_LOG"'
    ZELLIJ_SESSION_NAME=test-homelab ZELLIJ_PANE_ID="$(terminal_panes | awk -F'\t' '$5 == "192.0.2.2" {print $1; exit}')" run "$SSHL_SRC/host-info.sh" -f --pane
    [[ "$output" == fake-host-02* ]]
    ZELLIJ_SESSION_NAME=test-homelab ZELLIJ_PANE_ID=99 run "$SSHL_SRC/host-info.sh" -f --pane
    [ -z "$output" ]
    zj action go-to-tab 1
    zj action new-pane --floating -- sh -c "\"$SSHL_SRC/host-info.sh\" -f --pane > \"$TEST_TMP/pane-out\""
    wait_for 5 eval 'grep -q "^fake-host-01" "$TEST_TMP/pane-out"'
}

@test "Refresh facts in a pane that closes on exit still saves the facts" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    start_sshl
    local facts="$SSHL_STATE_OVERRIDE/host-info/192.0.2.1"
    mkdir -p "${facts%/*}"
    printf '7200\t5\n' > "$facts"
    zj action new-pane --floating --close-on-exit -- env SSH_DELAY=1 "$SSHL_SRC/host-info.sh" -f --pane
    facts_are() { [ "$(cat "$facts")" = "$1" ]; }
    wait_for 10 facts_are $'3600\t2'
}
