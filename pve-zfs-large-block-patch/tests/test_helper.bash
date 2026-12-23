setup() {
    PATCH_SRC="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
    SCRIPT="$PATCH_SRC/pve-zfs-large-block-patch.sh"
    FIXTURES="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)/fixtures"
    TEST_BIN="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)/bin"

    PATCH_TMP="$(mktemp -d)"
    # The script falls back to the real /usr/share/perl5 path when the override
    # is empty.
    [ -d "$PATCH_TMP" ] || { echo "mktemp -d failed" >&2; return 1; }
    mkdir -p "$PATCH_TMP/root"

    export PVE_ZFS_PATCH_FILE_OVERRIDE="$PATCH_TMP/root/ZFSPoolPlugin.pm"

    export PATH="$TEST_BIN:$PATH"
    export FAKE_PKG_STATE=installed
    export FAKE_PKG_VER=9.1.5
    export FAKE_SYSLOG="$PATCH_TMP/syslog"
    FILE="$PVE_ZFS_PATCH_FILE_OVERRIDE"
}

teardown() {
    # Several tests chmod 000 or 500 to force failure paths, so rm -rf needs help.
    chmod -R u+rwX "$PATCH_TMP" 2>/dev/null || true
    rm -rf "$PATCH_TMP"
    unset PVE_ZFS_PATCH_FILE_OVERRIDE FAKE_SYSLOG FAKE_MD5SUMS \
          FAKE_PKG_STATE FAKE_PKG_VER FAKE_PKG_RC FAKE_PKG_RAW
}

seed() {
    cp "$FIXTURES/$1" "$FILE"
}

# Makes the fake package's md5sums list name the current contents of FILE,
# as if the file on disk were the copy the package shipped.
package_ships_current_file() {
    export FAKE_MD5SUMS="$PATCH_TMP/md5sums"
    printf '%s  usr/share/perl5/PVE/Storage/ZFSPoolPlugin.pm\n' \
        "$(md5sum < "$FILE" | cut -d' ' -f1)" > "$FAKE_MD5SUMS"
}

# Puts a sed first on PATH that runs $2 when its first argument is $1, and the
# real sed otherwise.
stub_sed() {
    mkdir "$PATCH_TMP/bin"
    printf '#!/bin/bash\nif [ "$1" = "%s" ]; then\n    %s\n    exit\nfi\nexec "%s" "$@"\n' \
        "$1" "$2" "$(command -v sed)" > "$PATCH_TMP/bin/sed"
    chmod +x "$PATCH_TMP/bin/sed"
    PATH="$PATCH_TMP/bin:$PATH"
}
