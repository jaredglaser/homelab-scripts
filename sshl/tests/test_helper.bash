# shellcheck shell=bash disable=SC2034
# Unit tests run the real scripts with stand-ins for kitty, ssh, nmap and fzf,
# in a folder of their own. Each stand-in logs its arguments in $T/<name>.log.

setup() {
    SRC="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    # An empty T would send the scripts to the real home folder.
    T="$(mktemp -d)" && [[ -d "$T" ]] || return 1
    export T HOME="$T/home" XDG_STATE_HOME="$T/state" SSHL_DIR_OVERRIDE="$T/data" TMPDIR="$T/tmp"
    export PATH="$T/bin:$PATH" KITTY_WINDOW_ID=1 TERM=xterm-256color
    unset KITTY_LISTEN_ON TMUX
    mkdir -p "$T"/{home,state/sshl,data,tmp,bin}
    CACHE="$T/data/ips.cache" IGNORED="$T/data/ignored.cache" CONFIG="$T/data/config"
    echo "subnet=192.0.2.0/24" > "$CONFIG"
    stub ssh 'exit 255'
    stub nmap 'exit 0'
    stub fzf 'exit 130'
    stub kitten 'exit 1'
    stub kitty '[[ "$1" != --version ]] || echo "kitty 0.51.1 created by Kovid Goyal"'
    # Reverse DNS would ask a real server.
    stub getent 'exit 2'
}

teardown() { rm -rf "$T"; }

stub() {
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$T/%s.log"\n%s\n' "$1" "$2" > "$T/bin/$1"
    chmod +x "$T/bin/$1"
    hash -r
}

# "! command" does not fail a bats test, this does.
refute() { if "$@"; then return 1; fi; }

# What nmap prints for these addresses.
found() { stub nmap "printf 'Host: %s ()\tPorts: 22/open/tcp//ssh///\n' $*"; }

# A snapshot of every file, to compare before and after.
files() { find "$T/data" "$T/tmp" "$T/state" -type f ! -name '*.lock' -exec md5sum {} + | sort; }
