#!/bin/bash
# Maintains the -L (--large-block) flag in PVE's ZFS send command.
# Required for replication of datasets with recordsize > 128K.
#
# Without this patch, replication splits records into 128K chunks on the wire,
# which causes:
#   - Bloated/fragmented copies on the receive side
#   - Hard failures with "incremental send stream requires -L (--large-block),
#     to match previous receive" when migrating back to the source
#
# Runs after every dpkg invocation via the apt hook in
# /etc/apt/apt.conf.d/99-pve-zfs-large-block-patch
#
# The hook discards the exit code, so failures also go to syslog under the tag
# pve-zfs-L-patch. PVE_ZFS_PATCH_FILE_OVERRIDE exists for the test suite.

set -u
# In a UTF-8 locale, sed stops matching a comment at a byte that is not UTF-8.
export LC_ALL=C

FILE="${PVE_ZFS_PATCH_FILE_OVERRIDE:-/usr/share/perl5/PVE/Storage/ZFSPoolPlugin.pm}"
# The path as the package's md5sums list names it, whatever FILE points at.
PKG_PATH="usr/share/perl5/PVE/Storage/ZFSPoolPlugin.pm"
HOOK_FILE="/etc/apt/apt.conf.d/99-pve-zfs-large-block-patch"
PKG="libpve-storage-perl"
SELF="$0"
# Reinstalling with the hook still in place would patch the file again.
UNDO="remove $HOOK_FILE, then run apt-get install --reinstall $PKG"
# A send call whose arguments are plain strings up to its -L, so a conditional
# -L does not count. The letters are the zfs send flags that take no value.
LARGE_BLOCK_SEND="\['zfs', 'send'(, '[^']*')*, '(-[DLPRSUVbcehnpsvw]*L[DLPRSUVbcehnpsvw]*|--large-block)'[],]"

if [ -t 2 ]; then
    RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
else
    RED=''; GREEN=''; YELLOW=''; BOLD=''; RESET=''
fi

prefix="${BOLD}[pve-zfs-L-patch]${RESET}"

# Only the first message line reaches syslog.
report_and_exit() {
    local label="$1" line
    shift
    for line in "$@"; do
        echo "${prefix} ${RED}${label}${RESET} - $line" >&2
    done
    logger -p daemon.err -t pve-zfs-L-patch -- "$1" 2>/dev/null || true
    exit 1
}

fail() { report_and_exit FAILED "$@"; }
warn() { report_and_exit WARNING "$@"; }

notice() {
    echo "${prefix} ${YELLOW}NOTICE${RESET} - $1" >&2
    logger -p daemon.notice -t pve-zfs-L-patch -- "$1" 2>/dev/null || true
    exit 0
}

require() {
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || fail "required command not found: $cmd"
    done
}

# Sets code to the file without comments, and bare_sends to the lines of it that
# hold a send call without -L. File descriptor 3 stays on the copy that was read,
# because apt can replace the file before is_package_copy checksums it.
read_file() {
    # sed exits 2 for a file it cannot open.
    command exec 3< "$FILE" || return 2
    code=$(sed -E 's/(^|[[:space:]])#.*//' /dev/fd/3) &&
    bare_sends=$(printf '%s\n' "$code" |
                 sed -nE "h; s/$LARGE_BLOCK_SEND//g; /\['zfs', 'send'/{g;p}")
}

has_pattern() { [[ $code == *"$1"* ]]; }

# True only when the file is byte-for-byte the copy the package shipped.
# A missing or unreadable md5sums list counts as "cannot tell", not as a match.
is_package_copy() {
    local want got
    want=$(dpkg-query --control-show "$PKG" md5sums 2>/dev/null \
           | awk -v p="$PKG_PATH" '$2 == p { print $1; exit }') || return 1
    [ -n "$want" ] || return 1
    got=$(md5sum /dev/fd/3) || return 1
    [ "${got%% *}" = "$want" ]
}

# Upstream may add a second send call next to the one this script knows.
warn_if_other_send_lacks_large_block() {
    local bare="${bare_sends%%$'\n'*}"
    [ -z "$bare" ] && return 0
    warn "$FILE has another send call without -L: ${bare#"${bare%%[![:space:]]*}"}" \
         "$1" \
         "Replication for >128K recordsize datasets may be broken."
}

require sed awk md5sum dpkg-query dpkg

pkg_state=""
pkg_ver=""
pkg_info=$(dpkg-query -W -f='${db:Status-Status}|${Version}' "$PKG" 2>&1); pkg_rc=$?
case "$pkg_rc" in
    0)
        case "$pkg_info" in
            *"|"*) pkg_state="${pkg_info%%|*}"; pkg_ver="${pkg_info##*|}" ;;
            # Debian versions never contain a pipe.
            *) fail "dpkg-query returned unparsable output for $PKG: $pkg_info" ;;
        esac
        ;;
    # dpkg-query exits 1 for a package it has no record of.
    1) ;;
    *) fail "cannot determine $PKG status: $pkg_info" \
            "Refusing to guess at an unknown package state." ;;
esac

# half-installed, unpacked and triggers-pending are present states too.
case "$pkg_state" in
    ""|not-installed|config-files) pkg_present=0 ;;
    *)                             pkg_present=1 ;;
esac

if [ -L "$FILE" ] && [ ! -e "$FILE" ]; then
    fail "$FILE is a broken symlink." \
         "Point it at the real ZFSPoolPlugin.pm or remove it, then re-run."
fi

if [ ! -e "$FILE" ]; then
    if [ "$pkg_present" -eq 1 ]; then
        warn "$PKG is $pkg_state but $FILE is missing." \
             "Upstream may have moved the file. Manual review required." \
             "Replication for >128K recordsize datasets may be broken."
    fi

    echo "${prefix} ${YELLOW}NOT INSTALLED${RESET} - $PKG is absent and $FILE does not exist. Nothing to patch." >&2
    echo "${prefix} ${YELLOW}NOT INSTALLED${RESET} - This node does not need the patch. To stop this message, remove:" >&2
    echo "${prefix} ${YELLOW}NOT INSTALLED${RESET} -   $SELF" >&2
    echo "${prefix} ${YELLOW}NOT INSTALLED${RESET} -   $HOOK_FILE" >&2
    exit 0
fi

if [ ! -f "$FILE" ]; then
    fail "$FILE is a $(stat -Lc %F "$FILE"), not a regular file."
fi

# libpve-storage-perl 9.1.3 added -U (--no-preserve-encryption) to the send flags.
if dpkg --compare-versions "$pkg_ver" ge "9.1.3"; then
    FLAGS="-RpvU"
else
    FLAGS="-Rpv"
fi
ORIGINAL_PATTERN="my \$cmd = ['zfs', 'send', '$FLAGS']"
TARGET_PATTERN="my \$cmd = ['zfs', 'send', '${FLAGS}L']"

read_file || fail "cannot read $FILE (sed exit $?). Check permissions and disk health."
if ! has_pattern "$ORIGINAL_PATTERN"; then
    if [[ $code =~ $LARGE_BLOCK_SEND ]] && [ -z "$bare_sends" ] && is_package_copy; then
        notice "Proxmox now sends -L in the replication send call, so this patch changed nothing. Check that replication keeps large blocks, then open an issue at https://github.com/jaredglaser/homelab-scripts/issues so the script can be updated or retired."
    fi
    if has_pattern "$TARGET_PATTERN"; then
        warn_if_other_send_lacks_large_block "The known send call already had -L, so nothing was patched."
        echo "${prefix} ${GREEN}OK${RESET} - patch already present in $FILE (no changes needed)" >&2
        exit 0
    fi
    warn "$FILE does not contain expected pattern." \
         "Upstream code may have changed. Manual review required." \
         "Searched for: $ORIGINAL_PATTERN" \
         "The known send call was not found, so nothing was patched." \
         "Replication for >128K recordsize datasets may be broken."
fi

# Apply the patch. sed -i replaces the path it is given. --follow-symlinks
# resolves the symlink first. The part before the call matches what read_file
# keeps, so comments are not patched.
if ! sed -i --follow-symlinks \
     ":a; s/^\(\([^#]\|[^#[:space:]]#\)*my [$]cmd = \['zfs', 'send', '$FLAGS\)'\]/\1L']/; ta" "$FILE"; then
    fail "cannot write $FILE, so nothing was changed. Check that the disk is not full or read-only, then run this script again."
fi
if ! read_file || has_pattern "$ORIGINAL_PATTERN" || ! has_pattern "$TARGET_PATTERN"; then
    fail "$FILE is not correctly patched. To restore it, $UNDO and review manually."
fi

warn_if_other_send_lacks_large_block "The known send call was patched to add -L. To undo, $UNDO."

echo "${prefix} ${YELLOW}APPLIED${RESET} - patched $FILE to add -L flag. To undo, $UNDO." >&2
exit 0
