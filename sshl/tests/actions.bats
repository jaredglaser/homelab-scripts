#!/usr/bin/env bats

# The scan, ignored, jump and reconnect actions, the right-click menu and the
# drop notice. Unit tests stand in for zellij prompt with a function. The
# end-to-end tests skip without Zellij 0.46.

load test_helper

start_sshl() {
    "$SSHL_SRC/sshl" > "$TEST_TMP/sshl.out" 2>&1
}

# Records each call's arguments and stdin, then answers with $PROMPT_ANSWER
# and exits with $PROMPT_RC. The unit tests also drop the pauses that keep a
# message on screen.
fake_prompt() {
    sshl_prompt() {
        { printf 'ARGS:'; printf ' %s' "$@"; printf '\n'; [[ "$1" == notify ]] || cat; } >> "$TEST_TMP/prompt-calls"
        printf '%s' "${PROMPT_ANSWER:-}"
        return "${PROMPT_RC:-0}"
    }
}

# The real zellij, with each prompt notify call logged first.
log_notices() {
    local real
    real="$(command -v zellij)"
    stub_cmd zellij "[[ \"\$1 \$2\" == 'prompt notify' ]] && printf '%s\n' \"\$3\" >> '$TEST_TMP/notices'
exec '$real' \"\$@\""
}

# Keys typed into the session's terminal, as if by a person.
type_keys() { printf '%b' "$1" >&7; }
with_keyboard() {
    mkfifo "$TEST_TMP/keys"
    exec 7<>"$TEST_TMP/keys"
    export FAKE_TERM_INPUT="$TEST_TMP/keys"
}

# The hosts named have a tab, for unit tests that run with no session.
fake_tabs() {
    TAB_IPS=("$@")
    host_tabs() { local i; for i in "${!TAB_IPS[@]}"; do printf '%s\t%s\t%s\n' "$i" "$i" "${TAB_IPS[$i]}"; done; }
}

# Clicks a screen cell (button: 0 left, 2 right; column; row) and prints what
# Zellij drew after it, with the color codes taken out.
click_cell() {
    local before
    before=$(stat -c %s "$FAKE_TERM_OUT")
    type_keys "\033[<$1;$2;$3M\033[<$1;$2;$3m"
    sleep 2
    tail -c +"$((before + 1))" "$FAKE_TERM_OUT" | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g'
    type_keys '\033'
    sleep 1
}

floating_pane_count() {
    zj action list-panes --all --json | grep -c '"is_floating": true'
}

@test "scan: current hosts come ticked, and the ticked list decides the tabs" {
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.3\tfake-host-03'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    fake_tabs 192.0.2.1 192.0.2.3
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1 192.0.2.2 192.0.2.3); discovered_name=(["192.0.2.2"]="fake-host-02"); }
    PROMPT_ANSWER=$'192.0.2.3\n192.0.2.2\n'
    popup_scan 2>/dev/null
    grep -q '^ARGS: choose --multi --labels --title Ticked hosts get a tab --selected 192.0.2.1 --selected 192.0.2.3$' "$TEST_TMP/prompt-calls"
    grep -q $'^192.0.2.2\t192.0.2.2  fake-host-02  (new)$' "$TEST_TMP/prompt-calls"
    [ "$(cache_order)" = "192.0.2.3 192.0.2.2 " ]
    [ "$(cat "$SSHL_DIR_OVERRIDE/ignored.cache")" = $'192.0.2.1\tfake-host-01' ]
}

@test "scan: no new hosts shows w11, and the list still opens to remove a host" {
    seed_cache $'192.0.2.1\tfake-host-01'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    fake_tabs 192.0.2.1
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1); }
    PROMPT_ANSWER=$'192.0.2.1\n'
    popup_scan 2>/dev/null
    grep -q '^ARGS: notify Scan of 192.0.2.0/24 found no new hosts. --at bottom-right --no-pane-name --timeout 10s$' "$TEST_TMP/prompt-calls"
    grep -q '^ARGS: choose ' "$TEST_TMP/prompt-calls"
}

@test "scan: a cancelled list changes nothing" {
    seed_cache $'192.0.2.1\tfake-host-01'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    fake_tabs 192.0.2.1
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1 192.0.2.2); }
    PROMPT_RC=1
    popup_scan 2> "$TEST_TMP/err"
    grep -qx "No changes." "$TEST_TMP/err"
    [ "$(cat "$SSHL_DIR_OVERRIDE/ips.cache")" = $'192.0.2.1\tfake-host-01' ]
}

@test "scan: an answer that is not an address is not a host" {
    seed_cache $'192.0.2.1\tfake-host-01'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    fake_tabs 192.0.2.1
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1 192.0.2.2); }
    PROMPT_ANSWER=$'192.0.2.1\n$(touch /tmp/x)\n'
    popup_scan 2> "$TEST_TMP/err"
    grep -qx "No changes." "$TEST_TMP/err"
    [ "$(cat "$SSHL_DIR_OVERRIDE/ips.cache")" = $'192.0.2.1\tfake-host-01' ]
}

@test "scan: a host whose tab was closed comes unticked, and ticking it opens the tab again" {
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.3\tfake-host-03'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    fake_tabs 192.0.2.1
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1 192.0.2.3); }
    PROMPT_ANSWER=$'192.0.2.1\n192.0.2.3\n'
    popup_scan 2> "$TEST_TMP/err"
    grep -q '^ARGS: choose --multi --labels --title Ticked hosts get a tab --selected 192.0.2.1$' "$TEST_TMP/prompt-calls"
    grep -q $'^192.0.2.3\t192.0.2.3  fake-host-03  (no tab)$' "$TEST_TMP/prompt-calls"
    [ "$(cache_order)" = "192.0.2.1 192.0.2.3 " ]
}

@test "scan: unticking the last tab is refused when the other cached host has no tab" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    zj action close-tab-by-id "$(tab_id_for_ip 192.0.2.2)"
    wait_for 5 eval '[ -z "$(tab_id_for_ip 192.0.2.2)" ]'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1 192.0.2.2); }
    PROMPT_ANSWER=''
    popup_scan 2> "$TEST_TMP/err"
    grep -q "^Refusing: would leave zero hosts" "$TEST_TMP/err"
    [ -n "$(tab_id_for_ip 192.0.2.1)" ]
}

@test "scan: swapping the last tab for a closed one keeps the session" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    zj action close-tab-by-id "$(tab_id_for_ip 192.0.2.2)"
    wait_for 5 eval '[ -z "$(tab_id_for_ip 192.0.2.2)" ]'
    source "$SSHL_SRC/popup-scan.sh"
    fake_prompt
    sleep() { :; }
    scan_subnet() { discovered_ips=(192.0.2.1 192.0.2.2); }
    PROMPT_ANSWER=$'192.0.2.2\n'
    popup_scan 2> "$TEST_TMP/err"
    grep -qx "Opened 1 tab(s) again." "$TEST_TMP/err"
    wait_for 5 eval '[ -n "$(tab_id_for_ip 192.0.2.2)" ] && [ -z "$(tab_id_for_ip 192.0.2.1)" ]'
    session_exists
}

@test "ignored: a ticked host leaves the ignored list, and cancel changes nothing" {
    printf '%s\n' $'192.0.2.5\tfake-host-05' $'192.0.2.6\tfake-host-06' > "$SSHL_DIR_OVERRIDE/ignored.cache"
    source "$SSHL_SRC/popup-ignored.sh"
    fake_prompt
    sleep() { :; }
    PROMPT_RC=1
    popup_ignored 2>/dev/null
    [ "$(wc -l < "$SSHL_DIR_OVERRIDE/ignored.cache")" -eq 2 ]
    PROMPT_RC=0 PROMPT_ANSWER=$'192.0.2.5\n'
    popup_ignored 2>/dev/null
    grep -q $'^192.0.2.6\t192.0.2.6  fake-host-06$' "$TEST_TMP/prompt-calls"
    [ "$(cat "$SSHL_DIR_OVERRIDE/ignored.cache")" = $'192.0.2.6\tfake-host-06' ]
}

@test "ignored: with nothing ignored, a notice says so and no list opens" {
    source "$SSHL_SRC/popup-ignored.sh"
    fake_prompt
    sleep() { :; }
    popup_ignored
    [ "$(cat "$TEST_TMP/prompt-calls")" = "ARGS: notify No ignored hosts. --at bottom-right --no-pane-name --timeout 5s" ]
}

@test "the menu items and keys are in sshl's config, which Zellij accepts (AC14)" {
    needs_zellij
    write_zellij_config "$TEST_TMP/config.kdl"
    for label in "Reconnect host" "Refresh facts" "Scan for hosts" "Ignored hosts" "Jump to host"; do
        grep -q "item \"$label\"" "$TEST_TMP/config.kdl"
    done
    grep -q 'bind "R" .*popup-reconnect.sh' "$TEST_TMP/config.kdl"
    grep -q 'bind "H" .*popup-jump.sh' "$TEST_TMP/config.kdl"
    zellij --config "$TEST_TMP/config.kdl" setup --check 2>&1 | grep -q 'CONFIG FILE\]: Well defined'
}

@test "right-clicking a host pane opens its menu, and right-clicking the bar opens the bar menu" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    with_keyboard
    export FAKE_TERM_OUT="$TEST_TMP/screen"
    start_sshl
    wait_for 10 eval '[ "$(live_tab_names)" = "fake-host-01 " ]'
    sleep 2
    click_cell 2 30 15 > "$TEST_TMP/pane-menu"
    for label in "Reconnect host" "Refresh facts" "Scan for hosts" "Ignored hosts" "Jump to host"; do
        grep -q "$label" "$TEST_TMP/pane-menu"
    done
    click_cell 2 30 1 > "$TEST_TMP/bar-menu"
    for label in "Scan for hosts" "Ignored hosts" "Jump to host"; do
        grep -q "$label" "$TEST_TMP/bar-menu"
    done
    ! grep -q "Reconnect host" "$TEST_TMP/bar-menu"
}

@test "one click on the bar's menu button opens the menu of the pane you were in" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    with_keyboard
    export FAKE_TERM_OUT="$TEST_TMP/screen"
    start_sshl
    wait_for 10 eval '[ "$(live_tab_names)" = "fake-host-01 " ]'
    sleep 2
    host=$(zj action list-panes --json | python3 -c 'import json, sys; print([p["id"] for p in json.load(sys.stdin) if p.get("is_focused")][0])')
    click_cell 0 3 2 > "$TEST_TMP/button-menu"
    for label in "Reconnect host" "Refresh facts"; do
        grep -q "$label" "$TEST_TMP/button-menu"
    done
    focused=$(zj action list-panes --json | python3 -c 'import json, sys; print([p["id"] for p in json.load(sys.stdin) if p.get("is_focused")][0])')
    [ "$focused" = "$host" ]
}

@test "the bar row sits above the panes, and a pane floated and tiled again leaves it whole" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    with_keyboard
    export FAKE_TERM_OUT="$TEST_TMP/screen"
    start_sshl
    wait_for 10 eval '[ "$(live_tab_names)" = "fake-host-01 " ]'
    sleep 2
    click_cell 0 20 2 > /dev/null
    zj action toggle-pane-embed-or-floating
    zj action toggle-pane-embed-or-floating
    zj action list-panes --json > "$TEST_TMP/panes"
    python3 - "$TEST_TMP/panes" <<'PY'
import json, sys
panes = [p for p in json.load(open(sys.argv[1])) if not p["is_plugin"]]
bar = [p for p in panes if p["title"] == "sshl-bar"]
others = [p for p in panes if p["title"] != "sshl-bar"]
width = max(p["pane_x"] + p["pane_columns"] for p in panes)
assert len(bar) == 1 and bar[0]["pane_x"] == 0 and bar[0]["pane_columns"] == width, bar
assert others and all(p["pane_rows"] > 1 and not p["is_floating"] for p in others), others
assert all(p["pane_y"] > bar[0]["pane_y"] for p in others), (bar, others)
PY
}

@test "jump: picking a host goes to its tab" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    start_sshl
    source "$SSHL_SRC/popup-jump.sh"
    fake_prompt
    PROMPT_ANSWER="$(tab_id_for_ip 192.0.2.2)"
    popup_jump
    grep -q $'fake-host-01  192.0.2.1$' "$TEST_TMP/prompt-calls"
    wait_for 5 eval 'zj action list-tabs --state | awk "\$3 == \"fake-host-02\" && \$4 == \"true\"" | grep -q .'
}

@test "reconnect: reruns the exited panes of its own tab only" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    add_config "host.192.0.2.1.left_cmd=sh -c 'sleep 0.5; echo x >> $TEST_TMP/runs-1; exit 3'" \
               "host.192.0.2.2.left_cmd=sh -c 'sleep 0.5; echo x >> $TEST_TMP/runs-2; exit 3'"
    start_sshl
    wait_for 10 eval '[ "$(exited_host_panes "$(tab_id_for_ip 192.0.2.2)")" != "" ]'
    wait_for 10 eval '[ "$(exited_host_panes "$(tab_id_for_ip 192.0.2.1)")" != "" ]'
    source "$SSHL_SRC/popup-reconnect.sh"
    fake_prompt
    ZELLIJ_PANE_ID="$(terminal_panes | awk -F'\t' '$5 == "192.0.2.2" {print $1; exit}')" popup_reconnect
    wait_for 5 eval '[ "$(wc -l < "$TEST_TMP/runs-2")" -eq 2 ]'
    [ "$(wc -l < "$TEST_TMP/runs-1")" -eq 1 ]
}

@test "reconnect: with nothing exited, a notice says so" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    start_sshl
    source "$SSHL_SRC/popup-reconnect.sh"
    fake_prompt
    ZELLIJ_PANE_ID=0 popup_reconnect
    grep -q '^ARGS: notify fake-host-01: nothing to reconnect. Both panes are still running.' "$TEST_TMP/prompt-calls"
}

@test "a dropped host gets one notice naming it, for both its panes (w2)" {
    needs_zellij
    log_notices
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    add_config "host.192.0.2.2.left_cmd=sh -c 'sleep 1.5; exit 255'" "host.192.0.2.2.right_cmd=sh -c 'sleep 1.5; exit 255'"
    start_sshl
    wait_for 10 eval '[ -s "$TEST_TMP/notices" ]'
    sleep 1
    [ "$(cat "$TEST_TMP/notices")" = "fake-host-02 dropped. Press Enter in its pane to reconnect." ]
}

@test "a floating action pane that closes sends no drop notice" {
    needs_zellij
    log_notices
    seed_cache $'192.0.2.1\tfake-host-01'
    start_sshl
    zj action new-pane --floating --close-on-exit -- sh -c 'sleep 1'
    wait_for 5 eval '[ "$(floating_pane_count)" -eq 1 ]'
    wait_for 5 eval '[ "$(floating_pane_count)" -eq 0 ]'
    sleep 1
    [ ! -e "$TEST_TMP/notices" ]
}

@test "scan, typed by hand: Space ticks a new host and Enter adds its tab" {
    needs_zellij
    with_keyboard
    seed_cache $'192.0.2.1\tfake-host-01'
    start_sshl
    zj action new-pane --floating --close-on-exit -- "$SSHL_SRC/popup-scan.sh"
    wait_for 5 eval '[ "$(floating_pane_count)" -eq 1 ]'
    # No pane shows that the list is open, so allow the scan time to finish.
    # The list holds the ticked current host, then the new one.
    sleep 2
    type_keys '\033[B'; sleep 0.4
    type_keys ' '; sleep 0.4
    type_keys '\r'
    wait_for 10 eval '[ "$(live_tab_names)" = "fake-host-01 fake-host-02 " ]'
    [ "$(cache_order)" = "192.0.2.1 192.0.2.2 " ]
}

@test "Alt+o, typed by hand, moves a host one tab right and saves the order" {
    needs_zellij
    with_keyboard
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02' $'192.0.2.3\tfake-host-03'
    export SSHL_WATCH_POLL_OVERRIDE=1
    start_sshl
    wait_for 10 eval '[ "$(live_tab_names)" = "fake-host-01 fake-host-02 fake-host-03 " ]'
    wait_for 5 eval 'pgrep -f "sshl-watch.sh $session_name\$" >/dev/null'
    zj action go-to-tab 1
    sleep 1
    type_keys '\033o'
    wait_for 10 eval '[ "$(cache_order)" = "192.0.2.2 192.0.2.1 192.0.2.3 " ]'
}

@test "first run: every host the scan finds gets a tab, except ignored ones" {
    needs_zellij
    printf '%s\n' $'192.0.2.2\tfake-host-02' > "$SSHL_DIR_OVERRIDE/ignored.cache"
    start_sshl
    grep -q "Added every host found: 192.0.2.1 (fake-host-01). Press Ctrl+b S in the session to remove any." "$TEST_TMP/sshl.out"
    wait_for 10 eval '[ "$(live_tab_names)" = "fake-host-01 " ]'
    [ "$(cache_order)" = "192.0.2.1 " ]
}
