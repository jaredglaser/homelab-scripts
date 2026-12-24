# shellcheck shell=bash disable=SC2034
# Shared by sshl and the scripts it runs in kitty. Source this. Do not execute directly.

SSHL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SSHL_DIR_OVERRIDE:-$SSHL_DIR}/config"
CACHE_FILE="${SSHL_DIR_OVERRIDE:-$SSHL_DIR}/ips.cache"
IGNORED_FILE="${SSHL_DIR_OVERRIDE:-$SSHL_DIR}/ignored.cache"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/sshl"
LOCK_FILE="$STATE_DIR/hosts.lock"

# For every ssh that runs with nobody watching: a host that asks for a password fails instead of hanging.
SSH_BATCH=(ssh -n -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5
           -o ControlPath=none -o RemoteCommand=none -o LogLevel=ERROR)

# for_any_shell <script> [argument]: the command that runs a sh script on a
# host. The host's login shell reads it first, and fish and tcsh do not take
# the quotes and line breaks of a script, so those travel as numbers.
for_any_shell() {
    printf "exec sh -c 's=\$(printf %%b \"\$1\"); shift; eval \"\$s\"' sshl '%s' '%s'" \
        "$(printf %s "$1" | od -An -v -to1 | tr -d '\n' | sed 's/ /\\0/g')" "${2:-}"
}

# pane_state <kind> <status> <login> <reached> <known> <screen> <log>: sets state
# to what happened in a pane whose program is over. login: this try got in.
# reached: an earlier one did, and the shell has not ended on purpose since.
# known: this host runs commands, which not every router does. "closed" needs an
# answer from the host. A refusal needs ssh's own words, and that the login had
# begun: an end before that is the network, a proxy, or a host that is starting.
# log is what ssh wrote about its own connection, screen what came from a banner
# or a jump host. A jump host has no log, so there its words have to do.
pane_state() {
    local denied='Permission denied \(|authentication failures|No supported authentication' refused=false
    local screen="${6//$'\r'/}" closed='Connection closed by'
    local early="kex_exchange_identification: $closed remote host"$'\n'"$closed"
    [[ "$7" != *'SSH2_MSG_SERVICE_ACCEPT received'* || ! "$7" =~ $denied|$closed ]] || refused=true
    [[ ! "${screen//$early/}" =~ $denied|$closed\ [0-9a-f.:]+\ port ]] || refused=true
    [[ "$6$7" != *'Host key verification failed'* ]] || refused=true
    [[ "$6" != *'Unprivileged users are not permitted to log in'* ]] || refused=false
    case "$1 $2 $3" in
        custom*)      state=ended ;;
        *" false")
            state=unreachable
            ! $4 || $refused || state=lost ;;
        "tmux 42 "*)  state=no_tmux ;;
        "tmux 43 "*)  state=tmux_failed ;;
        "tmux 44 "*)  state=closed ;;
        "tmux 45 "*)  state=lost ;;
        tmux*)        state=no_tmux; ! $5 || state=lost ;;
        "plain 255 "*) state=lost_plain ;;
        plain*)       state=closed ;;
        *)            state=ended; [[ "$2 $5" != "255 true" ]] || state=lost ;;
    esac
}

die() {
    echo "$1" >&2
    exit 1
}

require() {
    command -v "$1" >/dev/null || die "Error: '$1' is required but not installed"
}

trim() {
    local v="${1#"${1%%[![:space:]]*}"}"
    printf '%s' "${v%"${v##*[![:space:]]}"}"
}

in_list() {
    local want="$1" item
    shift
    for item in "$@"; do [[ "$item" == "$want" ]] && return 0; done
    return 1
}

valid_ip() {
    local o
    [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
}

# Nothing else may reach nmap: a value such as "-iL /etc/shadow" is an nmap option.
valid_subnet() {
    local octet lo hi
    if [[ "$1" =~ ^(.+)/([0-9]{1,2})$ ]]; then
        valid_ip "${BASH_REMATCH[1]}" && (( 10#${1#*/} <= 32 ))
        return
    fi
    [[ "$1" =~ ^[0-9-]+(\.[0-9-]+){3}$ ]] || return 1
    for octet in ${1//./ }; do
        [[ "$octet" =~ ^[0-9]{1,3}(-[0-9]{1,3})?$ ]] || return 1
        lo=$(( 10#${octet%-*} )) hi=$(( 10#${octet#*-} ))
        (( lo <= hi && hi <= 255 )) || return 1
    done
}

# Names reach kitty's session file, tab titles and commands on the host, so
# only plain host name characters pass.
valid_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]]; }
valid_user() { [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9._-]{0,31}$ ]]; }

# Sets the config variables. Exits with the line number on a mistake.
load_config() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        cp "$SSHL_DIR/config.example" "$CONFIG_FILE" || die "Error: could not create $CONFIG_FILE. Check its folder's permissions and the free disk space."
        die "Created config from config.example. Review $CONFIG_FILE before re-running."
    fi

    subnet="" default_user=root left_cmd="" right_cmd='ssh -t {user}@{ip} htop' layout=horizontal
    config_notes=()
    declare -gA host_user=() host_name=() host_left_cmd=() host_right_cmd=()

    local line key value ip n=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line="$(trim "${line%%#*}")"
        [[ -z "$line" ]] && continue
        key="$(trim "${line%%=*}")"
        value="$(trim "${line#*=}")"
        [[ "$line" == *=* ]] || die "Error: line $n of $CONFIG_FILE: unknown key '$line'. Check the spelling, or delete the line."
        [[ -z "$value" ]] && continue
        ip="${key#host.}" ip="${ip%.*}"
        case "$key" in
            subnet)
                valid_subnet "$value" || die "Error: line $n of $CONFIG_FILE: subnet '$value' is not an address, an address/prefix such as 10.1.0.0/16, or an octet range such as 10.1.0-3.1-254."
                subnet="$value" ;;
            default_user|host.*.user) valid_user "$value" || config_invalid "$n" "$value" name ;;&
            host.*.name)              valid_name "$value" || config_invalid "$n" "$value" name ;;&
            host.*.user|host.*.name|host.*.left_cmd|host.*.right_cmd)
                valid_ip "$ip" || config_invalid "$n" "$ip" address ;;&
            default_user)     default_user="$value" ;;
            host.*.user)      host_user["$ip"]="$value" ;;
            host.*.name)      host_name["$ip"]="$value" ;;
            host.*.left_cmd)  host_left_cmd["$ip"]="$value" ;;
            host.*.right_cmd) host_right_cmd["$ip"]="$value" ;;
            # Every config made from the old config.example has this line, so
            # it means "the default" and not a command someone chose.
            left_cmd)  [[ "$value" == 'ssh {user}@{ip}' ]] || left_cmd="$value" ;;
            right_cmd) right_cmd="$value" ;;
            layout)
                case "$value" in
                    side-by-side|even-horizontal|main-vertical)  layout=horizontal ;;
                    stacked|even-vertical|main-horizontal|tiled) layout=vertical ;;
                    *) config_invalid "$n" "$value" layout ;;
                esac ;;
            terminal|session_name) config_notes+=("Note: line $n of $CONFIG_FILE: '$key' is no longer used. You can delete the line.") ;;
            *) die "Error: line $n of $CONFIG_FILE: unknown key '$key'. Check the spelling, or delete the line." ;;
        esac
    done < "$CONFIG_FILE"
    [[ -n "$subnet" ]] || die "Error: 'subnet' not set in $CONFIG_FILE"
}

config_invalid() {
    die "Error: line $1 of $CONFIG_FILE: '$2' is not a valid $3. Fix or delete the line."
}

# ips.cache holds the hosts in tab order and ignored.cache the ones a scan
# leaves out, both as "<ip><TAB><name>" lines.
declare -ga ips=() ignored_ips=()
declare -gA saved_name=()

read_hosts() {
    ips=() ignored_ips=() saved_name=()
    read_host_file "$CACHE_FILE" ips
    read_host_file "$IGNORED_FILE" ignored_ips
}

read_host_file() {
    local file="$1" ip name n=0
    local -n list="$2"
    [[ -f "$file" ]] || return 0
    while IFS=$'\t' read -r ip name || [[ -n "$ip" ]]; do
        n=$((n + 1))
        ip="$(trim "${ip%%#*}")"
        name="$(trim "$name")"
        [[ -z "$ip" ]] && continue
        if ! valid_ip "$ip"; then
            echo "Warning: skipping line $n of $file: not an IP address. Delete that line to stop this warning." >&2
            continue
        fi
        in_list "$ip" "${list[@]}" || list+=("$ip")
        if valid_name "$name"; then saved_name["$ip"]="$name"; fi
    done < "$file"
}

name_of() {
    printf '%s' "${host_name[$1]:-${saved_name[$1]:-$1}}"
}

lock_hosts() {
    mkdir -p "$STATE_DIR" && exec 6>"$LOCK_FILE" && flock 6
}

unlock_hosts() {
    exec 6>&-
}

# Writes both files, or neither: each is written in full next to the old one
# before either is replaced.
save_hosts() {
    local failed=""
    stage_host_file "$CACHE_FILE" "${ips[@]}" || failed="$CACHE_FILE"
    stage_host_file "$IGNORED_FILE" "${ignored_ips[@]}" || failed="$IGNORED_FILE"
    if [[ -n "$failed" ]]; then
        rm -f "$CACHE_FILE.tmp" "$IGNORED_FILE.tmp"
        die "Could not save $failed, so nothing was changed. Check its permissions and the free disk space, then try again."
    fi
    mv "$CACHE_FILE.tmp" "$CACHE_FILE" && mv "$IGNORED_FILE.tmp" "$IGNORED_FILE"
}

stage_host_file() {
    local file="$1" body="" ip
    shift
    for ip in "$@"; do body+="$ip"$'\t'"${saved_name[$ip]:-}"$'\n'; done
    printf '%s' "$body" 2>/dev/null > "$file.tmp"
}

# What to run in one pane of a host's tab, for the session file and for kitten @ launch.
pane_args() {
    printf -- '--env SSHL_HOST=%s sshl-pane.sh %s %s' "$2" "$1" "$2"
}

# Matches a host's tab or panes in kitty. Not by a user variable, because a
# program on a host can set those. A dot matches any character, but no other
# address has its three dots in the same places.
host_match() { printf 'env:SSHL_HOST=^%s$' "$1"; }
