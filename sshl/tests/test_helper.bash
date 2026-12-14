setup() {
    SSHL_SRC="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
    TEST_BIN="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)/bin"

    TEST_TMP="$(mktemp -d)"
    # sshl-lib.sh falls back to the real data and state folders when the
    # overrides are empty, which is what a failed mktemp gives.
    [ -d "$TEST_TMP" ] || { echo "mktemp -d failed" >&2; return 1; }
    export SSHL_DIR_OVERRIDE="$TEST_TMP/data"
    export SSHL_STATE_OVERRIDE="$TEST_TMP/state"
    # Each test gets its own Zellij server, so it cannot reach a real session.
    export ZELLIJ_SOCKET_DIR="$TEST_TMP/sock"
    export SSH_LOG="$TEST_TMP/ssh-calls"
    export TERM_LOG="$TEST_TMP/term-calls"
    export TERM=xterm-256color
    # A home with no Zellij config folder, as on a first run.
    export HOME="$TEST_TMP/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
    mkdir -p "$HOME"
    mkdir -p "$SSHL_DIR_OVERRIDE" "$ZELLIJ_SOCKET_DIR"
    unset ZELLIJ ZELLIJ_SESSION_NAME

    cat > "$SSHL_DIR_OVERRIDE/config" << 'CONF'
subnet=192.0.2.0/24
session_name=test-homelab
default_user=testuser
terminal=fake-term
left_cmd=sleep 300
right_cmd=sleep 300
zjstatus=zellij:compact-bar
CONF
    : > "$SSHL_DIR_OVERRIDE/ips.cache"
    : > "$SSHL_DIR_OVERRIDE/ignored.cache"

    STUB_BIN="$TEST_TMP/stub-bin"
    mkdir -p "$STUB_BIN"
    export PATH="$STUB_BIN:$TEST_BIN:$PATH"

    unset _SSHL_LIB
    source "$SSHL_SRC/sshl-lib.sh"
    load_config
}

# On a failed test, prints what the session looked like, so a CI failure
# shows more than the line that failed.
dump_failure() {
    [[ -n "${BATS_TEST_COMPLETED:-}" ]] && return 0
    {
        echo "--- sshl output"; cat "$TEST_TMP/sshl.out" 2>/dev/null
        echo "--- terminal calls"; cat "$TERM_LOG" 2>/dev/null
        if command -v zellij &>/dev/null; then
            echo "--- sessions"; zellij list-sessions --no-formatting 2>&1
            echo "--- tabs"; zellij --session "$session_name" action list-tabs 2>&1
            echo "--- zellij log"; tail -n 40 "${TMPDIR:-/tmp}/zellij-$(id -u)/zellij-log/zellij.log" 2>/dev/null | cut -c1-240
        fi
    } | sed 's/^/# /' 2>/dev/null >&3 || true
}

teardown() {
    dump_failure
    if command -v zellij &>/dev/null; then
        zellij kill-all-sessions --yes >/dev/null 2>&1 || true
        # The watcher ends with its session. Wait so no test leaves one behind.
        local _
        for _ in {1..30}; do
            pgrep -f "sshl-watch.sh $session_name\$" >/dev/null || break
            sleep 0.1
        done
    fi
    rm -rf "$TEST_TMP"
}

# Skips an end-to-end test when no Zellij 0.46 or newer is installed.
needs_zellij() {
    check_zellij 2>/dev/null || skip "needs Zellij 0.46 or newer"
}

# Write an executable stub that shadows a command for the current test only.
stub_cmd() {
    local name="$1" body="$2"
    printf '#!/usr/bin/env bash\n%s\n' "$body" > "$STUB_BIN/$name"
    chmod +x "$STUB_BIN/$name"
    # Without this, a command the test already ran stays hashed to its real path.
    hash -r
}

add_config() {
    printf '%s\n' "$@" >> "$SSHL_DIR_OVERRIDE/config"
}

seed_cache() {
    printf '%s\n' "$@" > "$SSHL_DIR_OVERRIDE/ips.cache"
}

# Runs load_config in a fresh shell, so a refused config cannot end the test.
run_load_config() {
    run bash -c 'unset _SSHL_LIB; source "$1/sshl-lib.sh"; load_config' _ "$SSHL_SRC"
}

# Host names of the live session's tabs, in tab order, space separated.
live_tab_names() {
    zj action list-tabs 2>/dev/null | awk 'NR > 1 {print $2 "\t" $3}' | sort -n | cut -f2 | tr '\n' ' '
}

wait_for() {
    local timeout="$1" _
    shift
    for _ in $(seq 1 $(( timeout * 10 ))); do
        "$@" && return 0
        sleep 0.1
    done
    echo "Timeout waiting for: $*" >&2
    return 1
}

cache_order() {
    cut -f1 "$SSHL_DIR_OVERRIDE/ips.cache" | tr '\n' ' '
}
