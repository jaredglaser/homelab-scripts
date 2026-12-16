# Shared library for sshl, host-info.sh and the popup scripts. Source this. Do not execute directly.
[[ -n "${_SSHL_LIB:-}" ]] && return 0
_SSHL_LIB=1

SSHL_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSHL_DIR="${SSHL_DIR_OVERRIDE:-$SSHL_SRC_DIR}"

CONFIG_FILE="${SSHL_DIR}/config"
INFO_SCRIPT="${SSHL_SRC_DIR}/host-info.sh"
WATCH_SCRIPT="${SSHL_SRC_DIR}/sshl-watch.sh"
CACHE_FILE="${SSHL_DIR}/ips.cache"
IGNORED_FILE="${SSHL_DIR}/ignored.cache"
STATE_DIR="${SSHL_STATE_OVERRIDE:-${XDG_STATE_HOME:-$HOME/.local/state}/sshl}"
TABS_DIR="${STATE_DIR}/tabs"
ZELLIJ_MIN_VERSION="0.46.0"
ZJSTATUS_DEFAULT="https://github.com/dj95/zjstatus/releases/download/v0.25.0/zjstatus.wasm"
# The status bar and frame colours of the tmux version (colour236, 238, 244,
# 252, 208 and 114).
# shellcheck disable=SC2034  # bar-row.sh draws with BAR_MID.
BAR_DARK="#303030" BAR_MID="#444444" BAR_DIM="#808080" BAR_TEXT="#d0d0d0"
BAR_ACCENT="#ff8700" BAR_OK="#87d787"

# Terminal colour escapes for one of the colours above.
ansi_fg() { local h="${1#\#}"; printf '\033[38;2;%d;%d;%dm' "0x${h:0:2}" "0x${h:2:2}" "0x${h:4:2}"; }
ansi_bg() { local h="${1#\#}"; printf '\033[48;2;%d;%d;%dm' "0x${h:0:2}" "0x${h:2:2}" "0x${h:4:2}"; }

# Shared by every ssh that runs without a person watching (hostname lookup,
# host facts), so a host that asks for a password fails fast instead of hanging.
# ServerAlive ends a login whose link drops part way, instead of after TCP's two hours.
SSH_BATCH_OPTS=(-o BatchMode=yes -o ConnectTimeout=3 -o ServerAliveInterval=5 -o ServerAliveCountMax=3
                -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)

trim() {
    local v="$1"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    printf '%s' "$v"
}

require() {
    if ! command -v "$1" &>/dev/null; then
        echo "Error: '$1' is required but not installed" >&2
        exit 1
    fi
}

valid_ip() {
    local ip="$1" o
    [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for o in "${BASH_REMATCH[@]:1}"; do
        (( 10#$o <= 255 )) || return 1
    done
}

valid_octet_spec() {
    local spec="$1" lo hi
    if [[ "$spec" =~ ^([0-9]{1,3})-([0-9]{1,3})$ ]]; then
        lo=$((10#${BASH_REMATCH[1]})); hi=$((10#${BASH_REMATCH[2]}))
        (( lo <= hi && hi <= 255 ))
    elif [[ "$spec" =~ ^[0-9]{1,3}$ ]]; then
        (( 10#$spec <= 255 ))
    else
        return 1
    fi
}

# Accepts an address, address/prefix, or nmap octet ranges (10.1.0-3.1-254).
# Anything else is refused, so a value like "-iL /etc/shadow" never reaches nmap.
valid_subnet() {
    local s="$1" addr prefix
    if [[ "$s" == */* ]]; then
        addr="${s%/*}"; prefix="${s#*/}"
        valid_ip "$addr" && [[ "$prefix" =~ ^[0-9]{1,2}$ ]] && (( 10#$prefix <= 32 ))
        return
    fi
    local IFS=.
    # shellcheck disable=SC2206  # splitting on dots is the point
    local -a parts=($s)
    [[ ${#parts[@]} -eq 4 && "$s" != *. ]] || return 1
    local p
    for p in "${parts[@]}"; do valid_octet_spec "$p" || return 1; done
}

# Host names end up in the layout file, tab titles and shell commands, so
# only plain hostname characters are allowed. Anything else shows as the address.
valid_name() {
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]]
}

valid_user() {
    [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9._-]{0,31}$ ]]
}

config_error() {
    echo "Error: line $1 of $CONFIG_FILE: $2" >&2
    exit 1
}

load_config() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        if [[ -f "${SSHL_SRC_DIR}/config.example" ]]; then
            cp "${SSHL_SRC_DIR}/config.example" "$CONFIG_FILE" || {
                echo "Error: failed to copy config.example to $CONFIG_FILE (check permissions and disk space)" >&2
                exit 1
            }
            echo "Created config from config.example. Review $CONFIG_FILE before re-running." >&2
        else
            echo "Error: config file not found at $CONFIG_FILE" >&2
        fi
        exit 1
    fi

    subnet=""
    session_name="homelab"
    default_user="root"
    left_cmd='ssh {user}@{ip}'
    right_cmd='ssh -t {user}@{ip} htop'
    terminal="konsole"
    terminal_exec=""
    terminal_exec_set=false
    layout="side-by-side"
    zjstatus="$ZJSTATUS_DEFAULT"

    declare -gA host_user=() host_name=() host_left_cmd=() host_right_cmd=()

    local line key value n=0 ip field
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line="${line%%#*}"
        line="$(trim "$line")"
        [[ -z "$line" ]] && continue
        [[ "$line" != *=* ]] && config_error "$n" "unknown key '$line'. Check the spelling, or delete the line."
        key="$(trim "${line%%=*}")"
        value="$(trim "${line#*=}")"
        case "$key" in
            subnet)
                valid_subnet "$value" || config_error "$n" "subnet '$value' is not an address, an address/prefix such as 10.1.0.0/16, or an octet range such as 10.1.0-3.1-254."
                subnet="$value" ;;
            session_name)
                valid_name "$value" || config_error "$n" "'$value' is not a valid name. Fix or delete the line."
                session_name="$value" ;;
            default_user)
                valid_user "$value" || config_error "$n" "'$value' is not a valid name. Fix or delete the line."
                default_user="$value" ;;
            left_cmd|right_cmd|terminal|zjstatus)
                [[ -n "$value" ]] || config_error "$n" "'$key' needs a value. Fill it in, or delete the line."
                printf -v "$key" '%s' "$value" ;;
            terminal_exec) terminal_exec="$value"; terminal_exec_set=true ;;
            layout)
                case "$value" in
                    side-by-side|even-horizontal|main-vertical|tiled) layout="side-by-side" ;;
                    stacked|even-vertical|main-horizontal)           layout="stacked" ;;
                    *) config_error "$n" "layout '$value' is not side-by-side or stacked." ;;
                esac ;;
            host.*.user|host.*.name|host.*.left_cmd|host.*.right_cmd)
                field="${key##*.}"
                ip="${key#host.}"; ip="${ip%."$field"}"
                valid_ip "$ip" || config_error "$n" "'$ip' is not a valid address. Fix or delete the line."
                case "$field" in
                    user)
                        valid_user "$value" || config_error "$n" "'$value' is not a valid name. Fix or delete the line."
                        host_user["$ip"]="$value" ;;
                    name)
                        valid_name "$value" || config_error "$n" "'$value' is not a valid name. Fix or delete the line."
                        host_name["$ip"]="$value" ;;
                    left_cmd|right_cmd)
                        [[ -n "$value" ]] || config_error "$n" "'$key' needs a value. Fill it in, or delete the line."
                        if [[ "$field" == left_cmd ]]; then host_left_cmd["$ip"]="$value"; else host_right_cmd["$ip"]="$value"; fi ;;
                esac ;;
            *) config_error "$n" "unknown key '$key'. Check the spelling, or delete the line." ;;
        esac
    done < "$CONFIG_FILE"

    if [[ -z "$subnet" ]]; then
        echo "Error: 'subnet' not set in $CONFIG_FILE" >&2
        exit 1
    fi

    # A terminal= that already ends with its exec flag (konsole -e) keeps
    # working when terminal_exec= is not set.
    if ! $terminal_exec_set; then
        # shellcheck disable=SC2034 # read by sshl after load_config
        case "$terminal" in
            *" -e"|*" -x"|*" --") terminal_exec="" ;;
            *) terminal_exec="-e" ;;
        esac
    fi
}

# 0 when zellij is installed and at least ZELLIJ_MIN_VERSION.
check_zellij() {
    local found="none" v
    if command -v zellij &>/dev/null; then
        v="$(zellij --version 2>/dev/null || true)"
        v="${v##* }"
        [[ -n "$v" ]] && found="$v"
        if [[ "$found" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] \
           && [[ "$(printf '%s\n%s\n' "$ZELLIJ_MIN_VERSION" "${BASH_REMATCH[0]}" | sort -V | head -n1)" == "$ZELLIJ_MIN_VERSION" ]]; then
            return 0
        fi
    fi
    echo "Error: sshl needs Zellij 0.46 or newer, and found $found. Install it from https://zellij.dev, then run sshl again." >&2
    return 1
}

# ips.cache holds the hosts in tab order, one `<ip>\t<name>` per line.
# ignored.cache has the same format. Hosts listed there never come back
# from a scan until they are un-ignored.

declare -ga ips=()
declare -gA cached_name=()
# shellcheck disable=SC2034 # the ignored list is read by the scripts that source this file
declare -ga ignored_ips=()
# shellcheck disable=SC2034
declare -gA ignored_name=()

# Reads a host file into the named array and map. A line that is not an
# address is skipped with a warning; a name that is not a plain hostname is
# dropped so the host shows by its address.
_read_host_file() {
    local file="$1"
    local -n _rhf_ips=$2 _rhf_names=$3
    _rhf_ips=()
    _rhf_names=()
    # Explicit `return 0`: a bare return would pass on the [[ -f ]] status
    # and trip set -e in callers when the file is absent.
    [[ -f "$file" ]] || return 0
    local c_ip c_name n=0
    while IFS=$'\t' read -r c_ip c_name || [[ -n "$c_ip" ]]; do
        n=$((n + 1))
        c_ip="$(trim "${c_ip%%#*}")"
        c_name="$(trim "$c_name")"
        [[ -z "$c_ip" ]] && continue
        if ! valid_ip "$c_ip"; then
            echo "Warning: skipping line $n of $file: not an IP address. Delete that line to stop this warning." >&2
            continue
        fi
        _rhf_ips+=("$c_ip")
        if [[ -n "$c_name" ]] && valid_name "$c_name"; then _rhf_names["$c_ip"]="$c_name"; fi
    done < "$file"
}

read_cache()   { _read_host_file "$CACHE_FILE" ips cached_name; }
read_ignored() { _read_host_file "$IGNORED_FILE" ignored_ips ignored_name; }

# Temp file then rename, so a failed write (ENOSPC included) keeps the old
# file. Returns non-zero on any failure so callers can tell before they
# touch the live session.
_write_host_file() {
    local dest="$1"
    local -n _whf_ips=$2 _whf_names=$3
    local tmp="${dest}.tmp.$$" body="" ip
    for ip in "${_whf_ips[@]}"; do
        body+="$ip"$'\t'"${_whf_names[$ip]:-}"$'\n'
    done
    if ! printf '%s' "$body" > "$tmp" || ! mv "$tmp" "$dest"; then
        rm -f "$tmp"
        return 1
    fi
}

write_cache()   { _write_host_file "$CACHE_FILE" ips cached_name; }

# The watcher and a scan both read, change and write the cache. Each holds
# this lock from its read to its write, so neither loses the other's change.
lock_cache() {
    exec 6>"$CACHE_FILE.lock" && flock -w 10 6
}
unlock_cache() {
    exec 6>&-
}
write_ignored() { _write_host_file "$IGNORED_FILE" ignored_ips ignored_name; }

declare -ga discovered_ips=()
declare -gA discovered_name=()

# The marker line keeps a login banner or motd from being read as the name.
resolve_remote_hostname() {
    local ip="$1"
    local user="${host_user[$ip]:-$default_user}"
    local out name
    out=$(ssh "${SSH_BATCH_OPTS[@]}" "$user@$ip" 'printf "SSHL_HOSTNAME=%s\n" "$(hostname -s)"' 2>/dev/null) || return 1
    name="$(printf '%s\n' "$out" | sed -n 's/^SSHL_HOSTNAME=//p' | head -n1)"
    name="$(trim "$name")"
    valid_name "$name" && printf '%s' "$name"
}

# Run nmap, populate discovered_ips/discovered_name. No file writes.
scan_subnet() {
    require nmap
    discovered_ips=()
    discovered_name=()

    echo "Scanning $subnet for live hosts..." >&2
    local nmap_tmp names_tmp
    nmap_tmp="$(mktemp)"
    names_tmp="$(mktemp)"
    # A scan stopped part way (Ctrl+C, closed pane) still removes its files.
    trap 'rm -f "$nmap_tmp" "$names_tmp"' EXIT
    trap 'rm -f "$nmap_tmp" "$names_tmp"; exit 130' INT TERM HUP

    # -oG to a file keeps host records out of stdout, leaving only the
    # human-readable progress lines.
    nmap -Pn -n -p 22 --open --min-parallelism 32 --max-rtt-timeout 50ms --max-retries 1 -oG "$nmap_tmp" -- "$subnet" \
        | {
            local current_prefix="" line ip prefix
            while IFS= read -r line; do
                [[ "$line" != "Nmap scan report for "* ]] && continue
                ip="${line#Nmap scan report for }"
                prefix="${ip%.*}"
                if [[ "$prefix" != "$current_prefix" ]]; then
                    echo "  $prefix.0/24:" >&2
                    current_prefix="$prefix"
                fi
                echo "    $ip" >&2
            done
        }

    local scanned
    mapfile -t scanned < <(awk '/22\/open/{print $2}' "$nmap_tmp" | sort -V)

    if [[ ${#scanned[@]} -eq 0 ]]; then
        echo "No live hosts found in $subnet" >&2
        rm -f "$nmap_tmp" "$names_tmp"
        trap - EXIT INT TERM HUP
        return 0
    fi

    echo "Resolving hostnames for ${#scanned[@]} host(s)..." >&2
    local ip name
    for ip in "${scanned[@]}"; do
        valid_ip "$ip" || continue
        (
            name="${host_name[$ip]:-}"
            if [[ -z "$name" ]]; then
                name="$(resolve_remote_hostname "$ip" || true)"
            fi
            if [[ -z "$name" ]]; then
                name="$(getent hosts "$ip" 2>/dev/null | awk '{print $2}' | head -n1 || true)"
                name="${name%%.*}"
                valid_name "$name" || name=""
            fi
            printf '%s\t%s\n' "$ip" "$name"
        ) >>"$names_tmp" &
    done
    wait
    while IFS=$'\t' read -r ip name; do
        discovered_ips+=("$ip")
        [[ -n "$name" ]] && discovered_name["$ip"]="$name"
    done < <(sort -V "$names_tmp")
    rm -f "$nmap_tmp" "$names_tmp"
    trap - EXIT INT TERM HUP
}

resolve_hostname() {
    local ip="$1"
    if [[ -n "${host_name[$ip]:-}" ]]; then
        printf '%s' "${host_name[$ip]}"
    elif [[ -n "${cached_name[$ip]:-}" ]]; then
        printf '%s' "${cached_name[$ip]}"
    elif [[ -n "${discovered_name[$ip]:-}" ]]; then
        printf '%s' "${discovered_name[$ip]}"
    else
        printf '%s' "$ip"
    fi
}

substitute() {
    local tmpl="$1" ip="$2" user="$3" hostname="$4"
    tmpl="${tmpl//\{ip\}/$ip}"
    tmpl="${tmpl//\{user\}/$user}"
    tmpl="${tmpl//\{hostname\}/$hostname}"
    printf '%s' "$tmpl"
}

# A KDL string literal. Names are already plain hostnames, so this is the
# second guard for config commands and paths.
kdl_str() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '"%s"' "$s"
}

# Each host's panes start in their own folder, holding a `host` file that
# host-info.sh reads for the user and name.
prepare_tab_dir() {
    local ip="$1" user="$2" name="$3"
    local dir="$TABS_DIR/$ip"
    mkdir -p "$dir" || return 1
    printf '%s\t%s\t%s\n' "$ip" "$user" "$name" > "$dir/host.tmp.$$" && mv "$dir/host.tmp.$$" "$dir/host"
}

# The body of one host's tab: two command panes that stay open when their
# command exits, so Enter reconnects them. The last argument is bash's $0,
# unused by the command, and marks the pane's host. Zellij keeps the command
# line of an exited pane, so the mark survives a dropped ssh.
tab_body_kdl() {
    local ip="$1"
    local user name left right right_title dir split
    user="${host_user[$ip]:-$default_user}"
    name="$(resolve_hostname "$ip")"
    left="$(substitute "${host_left_cmd[$ip]:-$left_cmd}" "$ip" "$user" "$name")"
    right="$(substitute "${host_right_cmd[$ip]:-$right_cmd}" "$ip" "$user" "$name")"
    right_title="${host_right_cmd[$ip]:-$right_cmd}"
    right_title="${right_title##* }"
    [[ "$right_title" =~ ^[A-Za-z0-9._-]+$ ]] || right_title="right"
    dir="$TABS_DIR/$ip"
    split="vertical"
    [[ "$layout" == "stacked" ]] && split="horizontal"
    cat <<EOF
        pane split_direction="$split" {
            pane name=$(kdl_str "ssh $user@$name") command="bash" cwd=$(kdl_str "$dir") focus=true {
                args "-c" $(kdl_str "$left") $(kdl_str "sshl-host=$ip")
            }
            pane name=$(kdl_str "$right_title") command="bash" cwd=$(kdl_str "$dir") {
                args "-c" $(kdl_str "$right") $(kdl_str "sshl-host=$ip")
            }
        }
EOF
}

# Each tab gets its own bar that names its host. A shared bar would have to
# ask which tab is active, and with two windows open Zellij marks both.
# Two rows, in the colours of the tmux version: the tabs, then the host.
# The host row's pane is two rows tall because Zellij draws the panes' top
# border over the row just above them, which here would be the host row.
status_bar_kdl() {
    local ip="$1"
    cat <<EOF
        pane size=1 borderless=true {
            plugin location=$(kdl_str "$zjstatus") {
                format_left   "{mode}#[bg=$BAR_ACCENT,fg=$BAR_DARK,bold]  {session}  #[bg=$BAR_DARK]  {tabs}"
                format_right  "#[bg=$BAR_DARK,fg=$BAR_DIM]$ip   #[bg=$BAR_DARK,fg=$BAR_OK]●#[bg=$BAR_DARK,fg=$BAR_TEXT] {command_hosts}   {command_clock}  "
                format_space  "#[bg=$BAR_DARK]"
                hide_frame_for_single_pane "false"
                mode_normal   ""
                mode_tmux     "#[bg=$BAR_TEXT,fg=$BAR_DARK,bold] PREFIX "
                tab_normal    "#[bg=$BAR_DARK,fg=$BAR_DIM]  {index} · {name}  "
                tab_active    "#[bg=$BAR_ACCENT,fg=$BAR_DARK,bold]  {index} · {name}  "
                command_hosts_command    $(kdl_str "$INFO_SCRIPT --hosts $session_name")
                command_hosts_format     "#[bg=$BAR_DARK,fg=$BAR_TEXT]{stdout}"
                command_hosts_interval   "5"
                command_hosts_rendermode "static"
                command_clock_command    $(kdl_str "date '+%-l:%M %p'")
                command_clock_format     "#[bg=$BAR_DARK,fg=$BAR_TEXT]{stdout}"
                command_clock_interval   "10"
                command_clock_rendermode "static"
            }
        }
        pane size=2 borderless=true name="sshl-bar" command="bash" {
            args $(kdl_str "$SSHL_SRC_DIR/bar-row.sh") $(kdl_str "$ip")
        }
EOF
}

# The whole session: the status bar on top of every tab, then one tab per host
# in cache order.
write_layout() {
    local dest="$1" ip name
    shift
    {
        echo "layout {"
        for ip in "$@"; do
            name="$(resolve_hostname "$ip")"
            echo "    tab name=$(kdl_str "$name") {"
            status_bar_kdl "$ip"
            tab_body_kdl "$ip"
            echo "    }"
        done
        echo "}"
    } > "$dest.tmp.$$" && mv "$dest.tmp.$$" "$dest"
}

# One tab for a running session.
write_tab_layout() {
    local dest="$1" ip="$2"
    {
        echo "layout {"
        echo "    tab {"
        status_bar_kdl "$ip"
        tab_body_kdl "$ip"
        echo "    }"
        echo "}"
    } > "$dest.tmp.$$" && mv "$dest.tmp.$$" "$dest"
}

# A Run action for one of sshl's scripts, in a floating pane that closes
# when the script ends: script, pane name, then the script's arguments.
sshl_run_kdl() {
    local script="$1" name="$2" arg out
    shift 2
    out="Run $(kdl_str "$SSHL_SRC_DIR/$script")"
    for arg in "$@"; do out+=" $(kdl_str "$arg")"; done
    printf '%s { floating true; close_on_exit true; name %s; }' "$out" "$(kdl_str "$name")"
}

# sshl's own Zellij config, passed in ZELLIJ_CONFIG_FILE, so these keys only exist
# in the sshl session.
write_zellij_config() {
    local dest="$1"
    cat > "$dest.tmp.$$" <<EOF || return 1
// Written by sshl on every run. Edits here are overwritten.
session_serialization false
show_startup_tips false
show_release_notes false
pane_frames true
mouse_mode true
// The click that focuses a pane also reaches it, as in tmux, so the bar's
// menu button opens the menu on the first click.
mouse_click_through true
// A new or re-tiled pane splits the largest pane, never the bar row.
// With stacked resize on, Zellij splits the last focused tiled pane, and after
// Make floating that can be the bar.
stacked_resize false
theme "sshl"

themes {
    sshl {
        frame_selected {
            base 255 135 0
            background 0
            emphasis_0 255 135 0
            emphasis_1 208 208 208
            emphasis_2 128 128 128
            emphasis_3 128 128 128
        }
    }
}

keybinds {
    tmux {
        bind "S" { $(sshl_run_kdl popup-scan.sh "Scan for hosts"); SwitchToMode "Normal"; }
        bind "I" { $(sshl_run_kdl popup-ignored.sh "Ignored hosts"); SwitchToMode "Normal"; }
        bind "H" { $(sshl_run_kdl popup-jump.sh "Jump to host"); SwitchToMode "Normal"; }
        bind "R" { $(sshl_run_kdl popup-reconnect.sh "Reconnect host"); SwitchToMode "Normal"; }
        bind "r" { $(sshl_run_kdl host-info.sh "Refresh facts" -f --pane); SwitchToMode "Normal"; }
    }
}

// The pane menu holds the host actions because a tab menu item cannot tell
// which tab was clicked. A pane's menu opens in its own tab, where the
// action's floating pane then finds the host.
context_menu {
    pane {
        item "Reconnect host" before="Paste" { $(sshl_run_kdl popup-reconnect.sh "Reconnect host"); }
        item "Refresh facts" before="Paste" { $(sshl_run_kdl host-info.sh "Refresh facts" -f --pane); }
        separator before="Paste"
        item "Scan for hosts" before="Paste" { $(sshl_run_kdl popup-scan.sh "Scan for hosts"); }
        item "Ignored hosts" before="Paste" { $(sshl_run_kdl popup-ignored.sh "Ignored hosts"); }
        item "Jump to host" before="Paste" { $(sshl_run_kdl popup-jump.sh "Jump to host"); }
        separator before="Paste"
    }
    // Only a bar plugin that asks Zellij for it opens this menu. zjstatus 0.25 does not.
    bar {
        item "Scan for hosts" before="New tab" { $(sshl_run_kdl popup-scan.sh "Scan for hosts"); }
        item "Ignored hosts" before="New tab" { $(sshl_run_kdl popup-ignored.sh "Ignored hosts"); }
        item "Jump to host" before="New tab" { $(sshl_run_kdl popup-jump.sh "Jump to host"); }
        separator before="New tab"
    }
}
EOF
    mv "$dest.tmp.$$" "$dest"
}

zj() {
    zellij --session "$session_name" "$@"
}

# The session is listed and running. An exited (resurrectable) session
# counts as absent, since sshl rebuilds from its cache instead.
session_exists() {
    zellij list-sessions --no-formatting 2>/dev/null \
        | awk -v s="$session_name" '$1 == s && !/EXITED/ {found=1} END {exit !found}'
}

# Tab ids of the live session in tab order.
live_tab_ids() {
    zj action list-tabs 2>/dev/null | awk 'NR > 1 && $1 ~ /^[0-9]+$/ {print $2 "\t" $1}' | sort -n | cut -f2
}

# One line per terminal pane of the live session:
# pane_id<TAB>tab_id<TAB>tab_position<TAB>exited (1 or 0)<TAB>ip<TAB>tab_name
# The ip comes from the sshl-host= mark on the pane, or is "-" when the pane
# has none. Zellij reuses ids, so they are only trusted as read now.
terminal_panes() {
    { zj action list-panes --all --json 2>/dev/null || true; } | awk '
        function num(s) { gsub(/[^0-9]/, "", s); return s }
        /\{ *$/ { depth++ }
        depth == 1 && /"id":/           { id = num($0) }
        depth == 1 && /"is_plugin":/    { plugin = ($0 ~ /true/) }
        depth == 1 && /"exited":/       { exited = ($0 ~ /true/) ? 1 : 0 }
        depth == 1 && /"tab_id":/       { tid = num($0) }
        depth == 1 && /"tab_position":/ { pos = num($0) }
        depth == 1 && /"tab_name":/ && match($0, /: *"[^"\\]*"/) { tname = substr($0, RSTART, RLENGTH); sub(/^: *"/, "", tname); sub(/"$/, "", tname) }
        depth == 1 && /"terminal_command":/ && match($0, /sshl-host=[0-9.]+"/) { ip = substr($0, RSTART + 10, RLENGTH - 11) }
        /^ *\},? *$/ {
            if (depth == 1 && !plugin && id != "" && tid != "" && pos != "")
                print id "\t" tid "\t" pos "\t" (exited ? 1 : 0) "\t" (ip == "" ? "-" : ip) "\t" (tname == "" ? "-" : tname)
            if (depth == 1) { id = ""; tid = ""; pos = ""; ip = ""; tname = ""; plugin = 0; exited = 0 }
            depth--
        }'
}

# position<TAB>tab_id<TAB>ip for each host tab of the live session, in tab order.
host_tabs() {
    terminal_panes | awk -F'\t' '$5 != "-" {print $3 "\t" $2 "\t" $5}' | sort -t$'\t' -k1,1n -k3,3 -u
}

tab_id_for_ip() {
    host_tabs | awk -F'\t' -v ip="$1" '!f && $3 == ip {print $2; f = 1}'
}

# The tab holding a pane. Ctrl+b r looks up its own floating pane this way,
# which finds the tab of the window that pressed the key.
pane_tab_id() {
    terminal_panes | awk -F'\t' -v want="$1" '!f && $1 == want {print $2; f = 1}'
}

# The host panes of a tab whose command has exited, as terminal_<id>.
exited_host_panes() {
    terminal_panes | awk -F'\t' -v tab="$1" '$2 == tab && $4 == 1 && $5 != "-" {print "terminal_" $1}'
}

# zellij prompt, named once so tests can stand in for it.
sshl_prompt() {
    zellij prompt "$@"
}

# Saves the live tab order to ips.cache. Hosts in the cache with no tab keep
# their place at the end, so a tab closed by hand comes back on --rebuild.
save_order_from_session() {
    session_exists || return 0
    local -A seen=()
    local -a order=()
    local ip
    while IFS=$'\t' read -r _ _ ip; do
        if ! valid_ip "$ip" || [[ -n "${seen[$ip]:-}" ]]; then continue; fi
        order+=("$ip"); seen["$ip"]=1
    done < <(host_tabs)
    (( ${#order[@]} > 0 )) || return 0
    lock_cache || return 1
    read_cache
    for ip in "${ips[@]}"; do
        [[ -z "${seen[$ip]:-}" ]] && order+=("$ip")
    done
    # A host whose tab is open but no longer cached (removed by a scan that
    # has not closed it yet) stays out.
    local -a kept=()
    local -A cached=()
    for ip in "${ips[@]}"; do cached["$ip"]=1; done
    for ip in "${order[@]}"; do [[ -n "${cached[$ip]:-}" ]] && kept+=("$ip"); done
    ips=("${kept[@]}")
    local rc=0
    write_cache || rc=1
    unlock_cache
    return "$rc"
}

wait_for_session() {
    local _
    for _ in {1..100}; do
        session_exists && return 0
        sleep 0.1
    done
    return 1
}

wait_for_tab_count() {
    local want="$1" _
    for _ in {1..100}; do
        (( $(live_tab_ids | wc -l) >= want )) && return 0
        sleep 0.1
    done
    return 1
}

stop_session() {
    zellij delete-session --force "$session_name" >/dev/null 2>&1 || true
    local _
    for _ in {1..50}; do
        session_exists || return 0
        sleep 0.1
    done
}

start_watcher() {
    setsid "$WATCH_SCRIPT" "$session_name" </dev/null >/dev/null 2>&1 9>&- &
    disown 2>/dev/null || true
}

# Adds a tab for a host to the running session.
add_host_tab() {
    local ip="$1" user name tab_layout
    user="${host_user[$ip]:-$default_user}"
    name="$(resolve_hostname "$ip")"
    prepare_tab_dir "$ip" "$user" "$name" || { echo "Warning: cannot prepare $TABS_DIR/$ip, skipping $ip" >&2; return 1; }
    tab_layout="$STATE_DIR/tab-$ip.kdl"
    write_tab_layout "$tab_layout" "$ip" || return 1
    zj action new-tab --layout "$tab_layout" --name "$name" >/dev/null 2>&1 || {
        echo "Warning: failed to create a tab for $ip ($name), skipping" >&2
        return 1
    }
}

close_host_tab() {
    local ip="$1" id
    id="$(tab_id_for_ip "$ip")"
    if [[ -z "$id" ]]; then
        echo "  warn: no tab found for $ip during remove. Run sshl --rebuild if it persists." >&2
        return 0
    fi
    zj action close-tab-by-id "$id" 2>/dev/null || true
}

# "ip (name), ip (name)" for the hosts given, for messages that name them.
format_host_list() {
    local out="" ip
    for ip in "$@"; do
        out+="${out:+, }$ip ($(resolve_hostname "$ip"))"
    done
    printf '%s' "$out"
}

# Writes the layout and config for the cached hosts. The terminal then
# starts the session from them.
prepare_build() {
    mkdir -p "$STATE_DIR" "$TABS_DIR" || { echo "Error: cannot create $STATE_DIR. Check its permissions." >&2; return 1; }
    if [[ ${#ips[@]} -eq 0 ]]; then
        echo "Error: cache is empty; nothing to build." >&2
        return 1
    fi
    local ip user name
    local -a built=() skipped=()
    for ip in "${ips[@]}"; do
        user="${host_user[$ip]:-$default_user}"
        name="$(resolve_hostname "$ip")"
        if prepare_tab_dir "$ip" "$user" "$name"; then
            built+=("$ip")
        else
            skipped+=("$ip")
        fi
    done
    if (( ${#built[@]} == 0 )); then
        echo "Error: no host got a tab, so there is no session to start. See the warnings above." >&2
        return 1
    fi
    if (( ${#skipped[@]} > 0 )); then
        echo "Skipped ${#skipped[@]} host(s): $(format_host_list "${skipped[@]}"). Fix the cause above and run 'sshl --rebuild' to retry." >&2
    fi
    ips=("${built[@]}")
    write_zellij_config "$STATE_DIR/config.kdl" || return 1
    write_layout "$STATE_DIR/layout.kdl" "${ips[@]}" || return 1
}
