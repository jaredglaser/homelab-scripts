# shellcheck shell=bash
# Drives the real sshl in the real kitty on a virtual display, against sshd in
# Docker containers. Nothing here reaches a real host or the user's files: ssh
# is the wrapper in bin/, which reads only this test's config and keys.

E2E="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

start_desktop() {
    T="$(mktemp -d)" && [[ -d "$T" ]] || return 1
    export HOME="$T/home" XDG_STATE_HOME="$T/state" SSHL_DIR_OVERRIDE="$T/data" E2E_DIR="$T"
    export XDG_CONFIG_HOME="$T/home/.config" XDG_CACHE_HOME="$T/home/.cache" XDG_RUNTIME_DIR="$T/run"
    export LIBGL_ALWAYS_SOFTWARE=1 TERM=xterm-256color
    # Otherwise kitty starts a dbus-daemon that outlives the test.
    export DBUS_SESSION_BUS_ADDRESS=disabled:
    unset KITTY_LISTEN_ON KITTY_WINDOW_ID TMUX WAYLAND_DISPLAY
    export PATH="$E2E/bin:$PATH"
    mkdir "$HOME" "$XDG_STATE_HOME" "$SSHL_DIR_OVERRIDE"
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    # From a path with a space, as a checkout may have.
    SSHL="$T/my scripts/sshl"
    mkdir -p "$SSHL"
    cp -r "$E2E"/../../{sshl,*.sh,kitty,config.example} "$SSHL/"
    ssh-keygen -q -t ed25519 -N "" -f "$T/key"
    printf '%s\n' "IdentityFile $T/key" "IdentitiesOnly yes" "UserKnownHostsFile $T/known_hosts" \
        "StrictHostKeyChecking accept-new" > "$T/ssh_config"
    printf '%s\n' "subnet=192.0.2.0/24" > "$SSHL_DIR_OVERRIDE/config"
    : > "$T/found"
    exec 4<> <(:)
    Xvfb -displayfd 4 -screen 0 1600x900x24 -nolisten tcp >/dev/null 2>&1 &
    XVFB=$!
    read -ru 4 DISPLAY
    export DISPLAY=":$DISPLAY"
    HOSTS=()
    # A network of its own, so that a restarted host gets its address back.
    NET="sshl-test-$$-$RANDOM"
    docker network create "$NET" >/dev/null
}

stop_desktop() {
    pkill -f -- "--listen-on unix:$T/state" || true
    kill "$XVFB" 2>/dev/null || true
    (( ${#HOSTS[@]} == 0 )) || docker rm -f "${HOSTS[@]}" >/dev/null
    docker network rm "$NET" >/dev/null
    # kitty writes to its cache until it is gone.
    until_ok 10 all_ended
    rm -rf "$T"
}

# Whether everything that this test started has ended. It all has E2E_DIR in its environment.
all_ended() { ! env -u E2E_DIR grep -qxzF "E2E_DIR=$T" /proc/[0-9]*/environ 2>/dev/null; }

# host <name> <debian> [setup command]: starts a container, waits for its sshd
# and saves it in ips.cache. Its address goes in IP_<name>.
host() {
    local id ip
    id="$(docker run -d --cap-add SYS_NICE --network "$NET" --hostname "$1" "sshl-test:$2" sh -c "${3:-:}; exec /usr/sbin/sshd -D -e")"
    HOSTS+=("$id")
    docker exec -i "$id" sh -c 'umask 077; cat > /root/.ssh/authorized_keys' < "$T/key.pub"
    ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$id")"
    printf -v "IP_${1//-/_}" '%s' "$ip"
    printf -v "ID_${1//-/_}" '%s' "$id"
    printf '%s\t%s\n' "$ip" "$1" >> "$SSHL_DIR_OVERRIDE/ips.cache"
    until_ok 20 ssh -o BatchMode=yes "root@$ip" true
}

# until_ok <seconds> <command...>: waits until the command succeeds.
until_ok() {
    local end=$(( SECONDS + $1 ))
    shift
    until "$@" >/dev/null 2>&1; do
        (( SECONDS < end )) || { echo "timed out: $*" >&2; state >&2; return 1; }
        sleep 0.1
    done
}

# What every tab and pane shows, to explain a timeout.
state() {
    local id line
    while IFS=$'\t' read -r id line; do
        echo "--- $line"
        k get-text --match "id:$id" 2>&1 | grep . | tail -n 20
    done < <(k ls 2>/dev/null | python3 -c '
import json, sys
for w in json.load(sys.stdin):
    for t in w["tabs"]:
        for p in t["windows"]:
            print(p["id"], "tab [%s] pane [%s] %s" % (t["title"], p["title"], " ".join(p["cmdline"][-3:])), sep="\t")' 2>/dev/null)
}

# "! command" does not fail a bats test, this does.
refute() { if "$@"; then return 1; fi; }

k() { kitten @ --to "unix:$T/state/sshl/kitty.sock" "$@"; }

open_sshl() {
    "$SSHL/sshl" || return 1
    WIN="$(xdotool search --sync --onlyvisible --class kitty | head -n 1)"
    xdotool windowfocus --sync "$WIN"
    # kitty.conf opens it at 160x45 cells. The cell depends on the font.
    local WIDTH HEIGHT
    eval "$(xdotool getwindowgeometry --shell "$WIN" | grep -E '^(WIDTH|HEIGHT)=')"
    CELL_W=$(( WIDTH / 160 )) CELL_H=$(( HEIGHT / 45 ))
}

pane() { printf 'cmdline:sshl-pane.sh and cmdline:%s and env:SSHL_HOST=^%s$' "$1" "${2//./[.]}"; }
# text <shell|command> <ip>: what a pane shows.
text() { k get-text --match "$(pane "$1" "$2")"; }
shows() { text "$1" "$2" | tr '\n' ' ' | tr -s ' ' | grep -qF -- "$3"; }
send() { k send-text --match "$(pane shell "$1")" "$2"; }
tabs() { k ls | python3 -c 'import json,sys; [print(t["title"]) for w in json.load(sys.stdin) for t in w["tabs"]]'; }
key() { xdotool key --clearmodifiers "$@"; }
# f_key <1-10>: by keycode, as a keyboard does it. With xkb-data 2.46 xdotool
# holds Alt when it is given the name F1, and the host then gets Alt+F1.
f_key() { key $(( 66 + $1 )); }
type_text() { xdotool type --clearmodifiers "$1"; }
# title <ip>, tab_title <ip>: the line above a host's shell, and its tab's name.
title() { k ls --match "$(pane shell "$1")" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["tabs"][0]["windows"][0]["title"])'; }
tab_title() { k ls --match "$(pane shell "$1")" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["tabs"][0]["title"])'; }
is() { [[ "$("${@:2}")" == "$1" ]]; }
on() { docker exec "$@"; }
on_quiet() { docker exec "$@" >/dev/null 2>&1; }
# A colour on the screen's top row, such as 'srgb(215,0,95)'.
tab_bar_has() { import -window root -crop "$(( CELL_W * 160 ))x$CELL_H+0+0" -format %c histogram:info: 2>/dev/null | grep -qF "$1"; }
# Mouse, in cells of the 160x45 window: column, row. Row 0 is the tab bar, row 1 the line above the shell.
point() { xdotool mousemove $(( $1 * CELL_W + CELL_W / 2 )) $(( $2 * CELL_H + CELL_H / 2 )); }
click() { point "$1" "$2"; xdotool click "${3:-1}"; }
drag() {
    local i
    point "$1" "$2"; xdotool mousedown 1
    # In steps, as a hand moves: kitty starts a drag only once the mouse has moved.
    for i in {1..6}; do point $(( $1 + ($3 - $1) * i / 6 )) "$4"; xdotool sleep 0.03; done
    xdotool mouseup 1
}
clipboard() { timeout 2 xclip -o -selection clipboard; }
shot() { import -window root "${SHOTS:-$T}/$1.png"; }
