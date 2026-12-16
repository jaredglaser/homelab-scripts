#!/usr/bin/env bats

load test_helper

@test "trim: strips leading and trailing whitespace" {
    [ "$(trim "   hello  ")" = "hello" ]
    [ "$(trim "")" = "" ]
}

@test "substitute: replaces all tokens in one template" {
    result=$(substitute "ssh {user}@{ip} # {hostname}" "10.0.0.1" "admin" "box01")
    [ "$result" = "ssh admin@10.0.0.1 # box01" ]
}

@test "read_cache: parses ip and name from tab-separated file" {
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    read_cache
    [ "${ips[*]}" = "192.0.2.1 192.0.2.2" ]
    [ "${cached_name[192.0.2.1]}" = "fake-host-01" ]
}

@test "read_cache: skips blank lines and returns empty when the file is absent" {
    printf '\n192.0.2.1\tfake-host-01\n\n' > "$SSHL_DIR_OVERRIDE/ips.cache"
    read_cache
    [ "${#ips[@]}" = "1" ]
    rm -f "$SSHL_DIR_OVERRIDE/ips.cache"
    read_cache
    [ "${#ips[@]}" = "0" ]
}

@test "read_cache: a line that is not an address is skipped with w8" {
    seed_cache $'192.0.2.1\tfake-host-01' $'not-an-ip\tbox' $'192.0.2.2\t'
    read_cache 2> "$TEST_TMP/err"
    [ "${ips[*]}" = "192.0.2.1 192.0.2.2" ]
    [ "$(cat "$TEST_TMP/err")" = "Warning: skipping line 2 of $SSHL_DIR_OVERRIDE/ips.cache: not an IP address. Delete that line to stop this warning." ]
}

@test "read_cache: a name with a quote or brace is dropped, so the host shows as its address (AC1)" {
    seed_cache $'192.0.2.1\tbad"name' $'192.0.2.2\tbad{name' $'192.0.2.3\tgood-name'
    read_cache
    [ -z "${cached_name[192.0.2.1]:-}" ]
    [ -z "${cached_name[192.0.2.2]:-}" ]
    [ "$(resolve_hostname 192.0.2.1)" = "192.0.2.1" ]
    [ "$(resolve_hostname 192.0.2.3)" = "good-name" ]
}

@test "write_cache: roundtrips ip and name through read_cache" {
    ips=("192.0.2.1" "192.0.2.2")
    cached_name[192.0.2.1]="fake-host-01"
    write_cache
    ips=()
    cached_name=()
    read_cache
    [ "${ips[*]}" = "192.0.2.1 192.0.2.2" ]
    [ "${cached_name[192.0.2.1]}" = "fake-host-01" ]
}

@test "write_ignored: roundtrips through read_ignored" {
    ignored_ips=("192.0.2.9")
    ignored_name[192.0.2.9]="old-host"
    write_ignored
    ignored_ips=()
    ignored_name=()
    read_ignored
    [ "${ignored_ips[0]}" = "192.0.2.9" ]
    [ "${ignored_name[192.0.2.9]}" = "old-host" ]
}

# The writers stage into "<file>.tmp.$$". Pointing that path at /dev/full
# makes every write fail with ENOSPC, which chmod cannot do for root.
@test "write_cache: a failed write returns non-zero and keeps the old cache" {
    seed_cache $'192.0.2.1\tfake-host-01'
    read_cache
    ln -s /dev/full "$SSHL_DIR_OVERRIDE/ips.cache.tmp.$$"
    if write_cache; then rc=0; else rc=1; fi
    [ "$rc" -eq 1 ]
    [ "$(cat "$SSHL_DIR_OVERRIDE/ips.cache")" = $'192.0.2.1\tfake-host-01' ]
    [ ! -e "$SSHL_DIR_OVERRIDE/ips.cache.tmp.$$" ]
}

@test "resolve_hostname: config name, then cache, then the address (AC13)" {
    host_name[192.0.2.1]="config-name"
    cached_name[192.0.2.1]="cache-name"
    cached_name[192.0.2.2]="cache-name-2"
    [ "$(resolve_hostname 192.0.2.1)" = "config-name" ]
    [ "$(resolve_hostname 192.0.2.2)" = "cache-name-2" ]
    [ "$(resolve_hostname 192.0.2.99)" = "192.0.2.99" ]
}

@test "config: an unknown key is refused with w3" {
    add_config "boguskey=somevalue"
    run_load_config
    [ "$status" -eq 1 ]
    [ "$output" = "Error: line 8 of $SSHL_DIR_OVERRIDE/config: unknown key 'boguskey'. Check the spelling, or delete the line." ]
}

@test "config: a line with no = is refused with w3" {
    add_config "justtext"
    run_load_config
    [ "$status" -eq 1 ]
    [ "$output" = "Error: line 8 of $SSHL_DIR_OVERRIDE/config: unknown key 'justtext'. Check the spelling, or delete the line." ]
}

@test "config: a bad subnet is refused with w4, and one starting with - never reaches nmap" {
    for bad in "10.1.0-3.x" "-iL /etc/shadow" "10.0.0.0/33" "10.0.0" "300.1.1.1"; do
        cp "$SSHL_DIR_OVERRIDE/config" "$TEST_TMP/config.base" 2>/dev/null || true
        sed -i '/^subnet=/d' "$SSHL_DIR_OVERRIDE/config"
        add_config "subnet=$bad"
        run_load_config
        [ "$status" -eq 1 ]
        [ "$output" = "Error: line 7 of $SSHL_DIR_OVERRIDE/config: subnet '$bad' is not an address, an address/prefix such as 10.1.0.0/16, or an octet range such as 10.1.0-3.1-254." ]
    done
}

@test "config: subnet forms nmap takes are accepted" {
    for good in "10.1.0.0/16" "192.168.1.5" "10.1.0-3.1-254"; do
        sed -i '/^subnet=/d' "$SSHL_DIR_OVERRIDE/config"
        add_config "subnet=$good"
        run_load_config
        [ "$status" -eq 0 ]
    done
}

@test "config: a host line with a bad address is refused with w5" {
    add_config "host.300.1.1.1.name=box"
    run_load_config
    [ "$status" -eq 1 ]
    [ "$output" = "Error: line 8 of $SSHL_DIR_OVERRIDE/config: '300.1.1.1' is not a valid address. Fix or delete the line." ]
}

@test "config: a host name with a quote or brace is refused with w5 (AC1)" {
    add_config 'host.192.0.2.1.name=bad"name{'
    run_load_config
    [ "$status" -eq 1 ]
    [ "$output" = "Error: line 8 of $SSHL_DIR_OVERRIDE/config: 'bad\"name{' is not a valid name. Fix or delete the line." ]
}

@test "config: a user starting with - is refused with w5" {
    add_config "host.192.0.2.1.user=-oProxyCommand=x"
    run_load_config
    [ "$status" -eq 1 ]
    [[ "$output" == *"'-oProxyCommand=x' is not a valid name. Fix or delete the line." ]]
}

@test "config: missing subnet is refused" {
    sed -i '/^subnet=/d' "$SSHL_DIR_OVERRIDE/config"
    run_load_config
    [ "$status" -eq 1 ]
    [[ "$output" == *"'subnet' not set"* ]]
}

@test "config: tmux layout names map to side-by-side or stacked" {
    add_config "layout=even-vertical"
    load_config
    [ "$layout" = "stacked" ]
    sed -i '/^layout=/d' "$SSHL_DIR_OVERRIDE/config"
    add_config "layout=tiled"
    load_config
    [ "$layout" = "side-by-side" ]
}

@test "config: terminal_exec defaults to -e, empty for a terminal that ends in its flag (AC11)" {
    load_config
    [ "$terminal_exec" = "-e" ]
    sed -i '/^terminal=/d' "$SSHL_DIR_OVERRIDE/config"
    add_config "terminal=konsole --hold -e"
    load_config
    [ "$terminal_exec" = "" ]
    sed -i '/^terminal=/d' "$SSHL_DIR_OVERRIDE/config"
    add_config "terminal=my-term --profile lab" "terminal_exec="
    load_config
    [ "$terminal" = "my-term --profile lab" ]
    [ "$terminal_exec" = "" ]
}

@test "check_zellij: older than 0.46 is refused with w1 (AC9)" {
    stub_cmd zellij 'echo "zellij 0.45.2"'
    run check_zellij
    [ "$status" -eq 1 ]
    [ "$output" = "Error: sshl needs Zellij 0.46 or newer, and found 0.45.2. Install it from https://zellij.dev, then run sshl again." ]
}

@test "check_zellij: 0.46.0 and later pass" {
    stub_cmd zellij 'echo "zellij 0.46.0"'
    run check_zellij
    [ "$status" -eq 0 ]
    stub_cmd zellij 'echo "zellij 0.100.1"'
    run check_zellij
    [ "$status" -eq 0 ]
}

@test "check_zellij: none installed is refused with w1 (AC9)" {
    # A stub that is not executable hides nothing, so build a PATH without zellij.
    nozj="$TEST_TMP/nozj"
    mkdir -p "$nozj"
    for c in bash sort head; do ln -s "$(command -v "$c")" "$nozj/$c"; done
    PATH="$nozj" run check_zellij
    [ "$status" -eq 1 ]
    [ "$output" = "Error: sshl needs Zellij 0.46 or newer, and found none. Install it from https://zellij.dev, then run sshl again." ]
}

@test "sshl: an old Zellij writes nothing (AC9)" {
    stub_cmd zellij 'echo "zellij 0.43.1"'
    run "$SSHL_SRC/sshl"
    [ "$status" -eq 1 ]
    [ ! -e "$SSHL_STATE_OVERRIDE" ]
}

@test "kdl_str: escapes quotes, backslashes and newlines (AC1)" {
    [ "$(kdl_str $'a"b\\c\nd{e}')" = '"a\"b\\c\nd{e}"' ]
}

@test "write_layout: a command with quotes and braces stays inside its string (AC1)" {
    host_left_cmd[192.0.2.1]='sh -c "echo } pane { ; touch /tmp/pwned"'
    write_layout "$TEST_TMP/layout.kdl" 192.0.2.1
    grep -qF 'args "-c" "sh -c \"echo } pane { ; touch /tmp/pwned\"" "sshl-host=192.0.2.1"' "$TEST_TMP/layout.kdl"
    [ "$(grep -c '^    tab ' "$TEST_TMP/layout.kdl")" -eq 1 ]
}

@test "resolve_remote_hostname: reads the marker line, not the banner around it (AC4)" {
    [ "$(resolve_remote_hostname 192.0.2.1)" = "fake-host-01" ]
}

@test "resolve_remote_hostname: a name with a quote or newline is not used (AC1)" {
    FAKE_REMOTE_NAME='bad"name' run resolve_remote_hostname 192.0.2.50
    [ -z "$output" ]
}

@test "scan_subnet: keeps hosts that neither ssh nor reverse DNS can name" {
    stub_cmd ssh 'exit 255'
    stub_cmd getent 'exit 2'
    scan_subnet 2>/dev/null
    [ "${discovered_ips[*]}" = "192.0.2.1 192.0.2.2" ]
    [ -z "${discovered_name[192.0.2.1]:-}" ]
    [ "$(resolve_hostname 192.0.2.1)" = "192.0.2.1" ]
}

@test "scan_subnet: names hosts from ssh through a login banner (AC4)" {
    scan_subnet 2>/dev/null
    [ "${discovered_name[192.0.2.1]}" = "fake-host-01" ]
    [ "${discovered_name[192.0.2.2]}" = "fake-host-02" ]
}

@test "scan_subnet: a scan stopped part way leaves no temporary files (AC12)" {
    export TMPDIR="$TEST_TMP/tmp"
    mkdir -p "$TMPDIR"
    stub_cmd nmap 'touch "$TMPDIR/nmap-started"; sleep 30'
    # Background jobs start with SIGINT ignored, so TERM and HUP stand in for Ctrl+C here.
    for sig in TERM HUP; do
        setsid bash -c 'unset _SSHL_LIB; source "$1/sshl-lib.sh"; load_config; scan_subnet' _ "$SSHL_SRC" 2>/dev/null &
        pid=$!
        wait_for 5 test -e "$TMPDIR/nmap-started"
        [ "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 ! -name nmap-started | wc -l)" -eq 2 ]
        kill -"$sig" -- "-$pid"
        wait "$pid" || true
        rm -f "$TMPDIR/nmap-started"
        [ -z "$(ls -A "$TMPDIR")" ]
    done
}

@test "write_zellij_config: sshl's keys are written to its own file, never the user's config (AC14)" {
    export XDG_CONFIG_HOME="$TEST_TMP/user-config"
    write_zellij_config "$TEST_TMP/sshl.kdl"
    grep -q 'bind "S"' "$TEST_TMP/sshl.kdl"
    grep -q 'session_serialization false' "$TEST_TMP/sshl.kdl"
    [ ! -e "$XDG_CONFIG_HOME/zellij" ]
}

@test "config: an empty command, terminal or zjstatus is refused" {
    for key in terminal left_cmd zjstatus host.192.0.2.1.right_cmd; do
        sed -i "/^${key//./\\.}=/d" "$SSHL_DIR_OVERRIDE/config"
        add_config "$key="
        run_load_config
        [ "$status" -eq 1 ]
        [[ "$output" == *": '$key' needs a value. Fill it in, or delete the line." ]]
        sed -i '$d' "$SSHL_DIR_OVERRIDE/config"
        add_config "$key=x"
    done
}

@test "host_tabs: reads each host tab from its panes' mark, in tab order" {
    stub_cmd zellij 'cat "$SAMPLE"'
    export SAMPLE="$TEST_TMP/panes.json"
    cat > "$SAMPLE" <<'JSON'
[
  {
    "id": 0,
    "is_plugin": true,
    "command_state": {
      "cwd": null
    },
    "tab_id": 4,
    "tab_position": 1,
    "terminal_command": null
  },
  {
    "id": 2,
    "is_plugin": false,
    "command_state": {
      "cwd": null
    },
    "tab_id": 4,
    "tab_position": 1,
    "terminal_command": "bash -c ssh root@192.0.2.7 sshl-host=192.0.2.7"
  },
  {
    "id": 1,
    "is_plugin": false,
    "tab_id": 2,
    "tab_position": 0,
    "terminal_command": "bash -c exit 3 sshl-host=192.0.2.5"
  },
  {
    "id": 3,
    "is_plugin": false,
    "tab_id": 6,
    "tab_position": 2,
    "terminal_command": "bash"
  }
]
JSON
    [ "$(host_tabs)" = $'0\t2\t192.0.2.5\n1\t4\t192.0.2.7' ]
    [ "$(tab_id_for_ip 192.0.2.7)" = "4" ]
    [ -z "$(tab_id_for_ip 192.0.2.9)" ]
}

@test "the watcher ends when the session is gone, even if the event stream hangs (AC6)" {
    stub_cmd zellij 'case "$*" in *events*) exec sleep 3011 ;; esac'
    SSHL_WATCH_POLL_OVERRIDE=1 "$WATCH_SCRIPT" "$session_name" &
    watcher=$!
    wait_for 5 eval '! kill -0 "$watcher" 2>/dev/null'
    wait_for 2 eval '! pgrep -f "sleep 3011" >/dev/null'
}
