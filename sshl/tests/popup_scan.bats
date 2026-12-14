#!/usr/bin/env bats

# apply_scan_diff is what a scan's picks run. The fzf picker in front of it
# is replaced by Zellij's own prompts in the next sshl PR.

load test_helper

@test "apply_scan_diff: writes the cache when no session exists yet (first run)" {
    source "$SSHL_SRC/popup-scan.sh"
    # shellcheck disable=SC2034,SC2079  # read by apply_scan_diff
    discovered_name=(["192.0.2.1"]="fake-host-01")
    # shellcheck disable=SC2034  # passed to apply_scan_diff by name
    local to_add=("192.0.2.1") to_remove=()
    apply_scan_diff to_add to_remove 2>/dev/null
    [ "$(cat "$SSHL_DIR_OVERRIDE/ips.cache")" = $'192.0.2.1\tfake-host-01' ]
}

@test "apply_scan_diff: refuses to leave zero hosts" {
    seed_cache $'192.0.2.1\tfake-host-01'
    read_cache
    source "$SSHL_SRC/popup-scan.sh"
    sleep() { :; }
    # shellcheck disable=SC2034  # passed to apply_scan_diff by name
    local to_add=() to_remove=("192.0.2.1")
    apply_scan_diff to_add to_remove 2> "$TEST_TMP/err"
    grep -q "Refusing: would leave zero hosts" "$TEST_TMP/err"
    [ "$(cat "$SSHL_DIR_OVERRIDE/ips.cache")" = $'192.0.2.1\tfake-host-01' ]
}

@test "apply_scan_diff: adds and removes tabs in the running session and ignores the removed host" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01' $'192.0.2.2\tfake-host-02'
    "$SSHL_SRC/sshl" >/dev/null 2>&1
    read_cache
    source "$SSHL_SRC/popup-scan.sh"
    sleep() { :; }
    # shellcheck disable=SC2034,SC2079  # read by apply_scan_diff
    discovered_name=(["192.0.2.3"]="fake-host-03")
    # shellcheck disable=SC2034  # passed to apply_scan_diff by name
    local to_add=("192.0.2.3") to_remove=("192.0.2.1")
    apply_scan_diff to_add to_remove 2> "$TEST_TMP/err"
    grep -q "Added 1, removed 1." "$TEST_TMP/err"
    wait_for 5 eval '[ "$(live_tab_names)" = "fake-host-02 fake-host-03 " ]'
    [ "$(cache_order)" = "192.0.2.2 192.0.2.3 " ]
    [ "$(cat "$SSHL_DIR_OVERRIDE/ignored.cache")" = $'192.0.2.1\tfake-host-01' ]
}

@test "apply_scan_diff: a host whose tab fails is reported and the rest are added" {
    needs_zellij
    seed_cache $'192.0.2.1\tfake-host-01'
    "$SSHL_SRC/sshl" >/dev/null 2>&1
    read_cache
    source "$SSHL_SRC/popup-scan.sh"
    sleep() { :; }
    # A file where the host's tab folder belongs makes that one host fail.
    : > "$TABS_DIR/192.0.2.2"
    # shellcheck disable=SC2034,SC2079  # read by apply_scan_diff
    discovered_name=(["192.0.2.2"]="fake-host-02" ["192.0.2.3"]="fake-host-03")
    # shellcheck disable=SC2034  # passed to apply_scan_diff by name
    local to_add=("192.0.2.2" "192.0.2.3") to_remove=()
    apply_scan_diff to_add to_remove 2> "$TEST_TMP/err"
    grep -q "No tab for 1 host(s): 192.0.2.2 (fake-host-02)." "$TEST_TMP/err"
    wait_for 5 eval '[ "$(live_tab_names)" = "fake-host-01 fake-host-03 " ]'
    [ "$(cache_order)" = "192.0.2.1 192.0.2.2 192.0.2.3 " ]
}
