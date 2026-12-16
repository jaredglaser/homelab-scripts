#!/usr/bin/env bats

load test_helper

info_cache() { printf '%s/host-info/%s' "$SSHL_STATE_OVERRIDE" "$1"; }

# Writes a facts cache for 192.0.2.1 that is <age> seconds old.
seed_facts() {
    local line="$1" age="$2" f
    f="$(info_cache 192.0.2.1)"
    mkdir -p "${f%/*}"
    printf '%s\n' "$line" > "$f"
    touch -d "@$(( $(date +%s) - age ))" "$f"
}

fact_logins() {
    [ -f "$SSH_LOG" ] || { echo 0; return; }
    grep -c SSHL_INFO "$SSH_LOG"
}

# The fetch runs in the background. It is done when its lock is free.
wait_for_fetch() {
    local lock; lock="$(info_cache 192.0.2.1).lock"
    wait_for 10 test -e "$lock"
    flock -w 10 "$lock" true
}

@test "host-info: first look prints w12 and fetches in the background" {
    run "$SSHL_SRC/host-info.sh" testuser 192.0.2.1
    [ "$status" -eq 0 ]
    [ "$output" = "192.0.2.1: no facts yet. Retrying in 5 minutes, or right-click its pane for Refresh facts." ]
    wait_for_fetch
    [ "$(cat "$(info_cache 192.0.2.1)")" = $'3600\t2' ]
}

@test "host-info: facts are read through a login banner (AC4)" {
    "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null
    wait_for_fetch
    run "$SSHL_SRC/host-info.sh" testuser 192.0.2.1
    [ "$output" = "192.0.2.1 · up 1h0m · updates 2 · < 1m" ]
}

@test "host-info: twenty tabs asking at once make one login (AC2)" {
    export SSH_DELAY=1
    local _
    for _ in $(seq 1 20); do
        "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null &
    done
    wait
    wait_for_fetch
    # Any caller that lost the race has exited by now. Give a straggler time to log in.
    sleep 1.5
    [ "$(fact_logins)" -eq 1 ]
}

@test "host-info: facts younger than a day make no login (AC3)" {
    seed_facts $'7200\t5' $(( 86400 - 120 ))
    run "$SSHL_SRC/host-info.sh" testuser 192.0.2.1
    [[ "$output" == "192.0.2.1 · up "*" · updates 5 · 23h" ]]
    sleep 0.5
    [ "$(fact_logins)" -eq 0 ]
}

@test "host-info: facts older than a day make one login (AC3)" {
    seed_facts $'7200\t5' $(( 86400 + 120 ))
    "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null
    wait_for_fetch
    [ "$(fact_logins)" -eq 1 ]
}

@test "host-info: a failed fetch is retried after 5 minutes, not before (AC3)" {
    seed_facts $'?\t?' 240
    "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null
    sleep 0.5
    [ "$(fact_logins)" -eq 0 ]
    seed_facts $'?\t?' 360
    "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null
    wait_for_fetch
    [ "$(fact_logins)" -eq 1 ]
}

@test "host-info: -f fetches fresh facts at once (AC3, Refresh facts)" {
    seed_facts $'7200\t5' 60
    "$SSHL_SRC/host-info.sh" -f testuser 192.0.2.1 >/dev/null
    wait_for_fetch
    [ "$(fact_logins)" -eq 1 ]
    [ "$(cat "$(info_cache 192.0.2.1)")" = $'3600\t2' ]
}

@test "host-info: -f has written the new facts when it returns" {
    seed_facts $'7200\t5' 60
    SSH_DELAY=1 "$SSHL_SRC/host-info.sh" -f testuser 192.0.2.1 >/dev/null
    [ "$(cat "$(info_cache 192.0.2.1)")" = $'3600\t2' ]
}

@test "host-info: a failed login is cached as unknown" {
    export FAKE_SSH_STATUS=255
    "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null
    wait_for_fetch
    [ "$(cat "$(info_cache 192.0.2.1)")" = $'?\t?' ]
}

@test "host-info: --tab, --pane or --hosts with nothing to read prints nothing" {
    run "$SSHL_SRC/host-info.sh" --tab 192.0.2.1
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run "$SSHL_SRC/host-info.sh" --tab 'bad"ip'
    [ -z "$output" ]
    ZELLIJ_SESSION_NAME=test-homelab ZELLIJ_PANE_ID=0 run "$SSHL_SRC/host-info.sh" -f --pane
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    ZELLIJ_SESSION_NAME='bad"name' ZELLIJ_PANE_ID=0 run "$SSHL_SRC/host-info.sh" -f --pane
    [ -z "$output" ]
    run "$SSHL_SRC/host-info.sh" --hosts 'bad"name'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(fact_logins)" -eq 0 ]
}

@test "host-info: a bad address or user never reaches ssh" {
    run "$SSHL_SRC/host-info.sh" testuser "192.0.2.1;rm"
    run "$SSHL_SRC/host-info.sh" "-oProxyCommand=x" 192.0.2.1
    [ -z "$output" ]
    [ "$(fact_logins)" -eq 0 ]
}

@test "host-info: an unwritable facts folder prints w7" {
    mkdir -p "$SSHL_STATE_OVERRIDE"
    # A file where the folder belongs fails mkdir, even for root.
    : > "$SSHL_STATE_OVERRIDE/host-info"
    run "$SSHL_SRC/host-info.sh" testuser 192.0.2.1
    [ "$output" = "host-info: cannot write to $SSHL_STATE_OVERRIDE/host-info. Check its permissions." ]
}

@test "host-info: no flock prints w6" {
    noflock="$TEST_TMP/noflock"
    mkdir -p "$noflock"
    local c
    for c in bash dirname mkdir cat sed head stat date; do ln -s "$(command -v "$c")" "$noflock/$c"; done
    PATH="$noflock" run "$SSHL_SRC/host-info.sh" testuser 192.0.2.1
    [ "$output" = "host-info: needs flock. Install util-linux." ]
}

@test "host-info: a fetch that hangs is ended, caches unknown and frees the lock (AC3)" {
    stub_cmd timeout '[ "$1" = 120 ] || exit 99; shift; "$@" & p=$!; ( sleep 1; pkill -P $p; kill $p ) 2>/dev/null & wait $p; exit 124'
    export SSH_DELAY=30
    "$SSHL_SRC/host-info.sh" testuser 192.0.2.1 >/dev/null
    wait_for_fetch
    [ "$(cat "$(info_cache 192.0.2.1)")" = $'?\t?' ]
}
