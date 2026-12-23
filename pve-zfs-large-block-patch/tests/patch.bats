#!/usr/bin/env bats

load test_helper

@test "patches the -RpvU variant to match the expected file exactly" {
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"APPLIED"* ]]
    diff "$FIXTURES/u-patched.pm" "$FILE"
}

@test "patches the pre-9.1.3 variant to match the expected file exactly" {
    export FAKE_PKG_VER=9.1.2
    seed plain.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    diff "$FIXTURES/plain-patched.pm" "$FILE"
}

@test "9.1.3 selects the -U variant" {
    export FAKE_PKG_VER=9.1.3
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    diff "$FIXTURES/u-patched.pm" "$FILE"
}

@test "9.1.4 selects the -U variant" {
    export FAKE_PKG_VER=9.1.4
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    diff "$FIXTURES/u-patched.pm" "$FILE"
}

@test "APPLIED line says how to undo" {
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"APPLIED - patched $FILE to add -L flag. To undo, remove /etc/apt/apt.conf.d/99-pve-zfs-large-block-patch, then run apt-get install --reinstall libpve-storage-perl."* ]]
}

@test "patching replaces the file instead of rewriting it in place" {
    seed u.pm
    local before
    before=$(stat -c %i "$FILE")
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(stat -c %i "$FILE")" != "$before" ]
}

@test "second run reports OK and writes nothing" {
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    local before
    before=$(stat -c %i:%Y "$FILE")
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
    [ "$(stat -c %i:%Y "$FILE")" = "$before" ]
}

@test "an already patched node with nowhere writable outside the file still reports OK" {
    # The package shipped the unpatched file, and the patched one is on disk.
    seed u.pm
    package_ships_current_file
    seed u-patched.pm
    chmod 500 "$PATCH_TMP/root"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
    diff "$FIXTURES/u-patched.pm" "$FILE"
    [ -z "$(find "$PATCH_TMP" -newer "$FILE" -not -path "$PATCH_TMP/syslog" -not -path "$PATCH_TMP" 2>/dev/null)" ]
}

@test "Proxmox shipping -L in the known form gives NOTICE and leaves the file alone" {
    seed u-patched.pm
    package_ships_current_file
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOTICE - Proxmox now sends -L in the replication send call, so this patch changed nothing. Check that replication keeps large blocks, then open an issue at https://github.com/jaredglaser/homelab-scripts/issues so the script can be updated or retired."* ]]
    diff "$FIXTURES/u-patched.pm" "$FILE"
    grep -q "^daemon.notice Proxmox now sends -L" "$FAKE_SYSLOG"
}

@test "Proxmox shipping --large-block gives NOTICE too" {
    printf "my \$cmd = ['zfs', 'send', '-RpvU', '--large-block'];\n" > "$FILE"
    package_ships_current_file
    cp "$FILE" "$PATCH_TMP/before"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOTICE"* ]]
    diff "$PATCH_TMP/before" "$FILE"
    grep -q "^daemon.notice " "$FAKE_SYSLOG"
}

@test "apt putting the stock file in place before the checksum gives no NOTICE" {
    seed u.pm
    package_ships_current_file
    seed u-patched.pm
    mkdir "$PATCH_TMP/bin"
    cat > "$PATCH_TMP/bin/dpkg-query" <<EOF
#!/bin/bash
if [ "\$1" = --control-show ]; then
    cp "$FIXTURES/u.pm" "$FILE.dpkg-new"
    mv "$FILE.dpkg-new" "$FILE"
fi
exec "$TEST_BIN/dpkg-query" "\$@"
EOF
    chmod +x "$PATCH_TMP/bin/dpkg-query"
    PATH="$PATCH_TMP/bin:$PATH" run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" != *"NOTICE"* ]]
    diff "$FIXTURES/u.pm" "$FILE"
}

@test "with no md5sums list a file with -L falls back to OK" {
    seed u-patched.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
    [[ "$output" != *"NOTICE"* ]]
}

@test "an md5sums list without this file falls back to OK" {
    seed u-patched.pm
    export FAKE_MD5SUMS="$PATCH_TMP/md5sums"
    printf '0123456789abcdef0123456789abcdef  usr/share/perl5/PVE/Storage/Other.pm\n' > "$FAKE_MD5SUMS"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
}

@test "patches repeated call sites on one line" {
    printf "my \$cmd = ['zfs', 'send', '-RpvU']; my \$cmd = ['zfs', 'send', '-RpvU'];\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(grep -oF -- "'-RpvU']" "$FILE" | wc -l)" -eq 0 ]
    [ "$(grep -oF -- "'-RpvUL']" "$FILE" | wc -l)" -eq 2 ]
}

@test "a half-patched file gets its remaining site patched" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL'];\nmy \$cmd = ['zfs', 'send', '-RpvU'];\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"APPLIED"* ]]
    [ "$(grep -oF -- "'-RpvU']" "$FILE" | wc -l)" -eq 0 ]
}

@test "symlinked target: real file is patched and the symlink survives" {
    cp "$FIXTURES/u.pm" "$PATCH_TMP/root/real.pm"
    ln -sfn real.pm "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -L "$FILE" ]
    diff "$FIXTURES/u-patched.pm" "$PATCH_TMP/root/real.pm"
}

@test "broken symlink is diagnosed as such" {
    ln -sfn /nonexistent/target.pm "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"broken symlink"* ]]
}

@test "a file that cannot be written is reported as unchanged" {
    seed u.pm
    chmod 500 "$PATCH_TMP/root"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED - cannot write $FILE, so nothing was changed. Check that the disk is not full or read-only, then run this script again."* ]]
    [[ "$output" != *"--reinstall"* ]]
    diff "$FIXTURES/u.pm" "$FILE"
    grep -q "^daemon.err cannot write" "$FAKE_SYSLOG"
}

@test "a patch that leaves an unpatched call behind gives the FAILED line with the restore step" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL'];\nmy \$cmd = ['zfs', 'send', '-RpvU'];\n" > "$FILE"
    stub_sed -i true
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED - $FILE is not correctly patched. To restore it, remove /etc/apt/apt.conf.d/99-pve-zfs-large-block-patch, then run apt-get install --reinstall libpve-storage-perl and review manually."* ]]
}

@test "a patch that loses the send call gives the FAILED line with the restore step" {
    seed u.pm
    stub_sed -i ': > "${@: -1}"'
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED - $FILE is not correctly patched. To restore it, remove /etc/apt/apt.conf.d/99-pve-zfs-large-block-patch, then run apt-get install --reinstall libpve-storage-perl and review manually."* ]]
}

@test "a file that cannot be read back after patching gives the FAILED line with the restore step" {
    seed u.pm
    stub_sed -i "$(command -v sed) \"\$@\" && chmod 000 \"\${@: -1}\""
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED - $FILE is not correctly patched. To restore it, remove /etc/apt/apt.conf.d/99-pve-zfs-large-block-patch, then run apt-get install --reinstall libpve-storage-perl and review manually."* ]]
    [[ "$output" != *"FAILED - cannot read"* ]]
}

@test "a failed check for other send calls after patching gives the FAILED line with the restore step" {
    seed u.pm
    stub_sed -nE "grep -q RpvUL '$FILE' && exit 4; $(command -v sed) \"\$@\""
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED - $FILE is not correctly patched. To restore it, remove "* ]]
}

@test "a failed check for other send calls is a FAILED, not an OK" {
    seed u-patched.pm
    stub_sed -nE 'exit 4'
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED - cannot read $FILE (sed exit 4). Check permissions and disk health."* ]]
}

@test "a target that is not a regular file is named as such" {
    mkdir -p "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"directory"* ]]
    [[ "$output" == *"not a regular file"* ]]
}

@test "unreadable target is reported as a read failure, not an upstream change" {
    seed u.pm
    chmod 000 "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED"* ]]
    [[ "$output" != *"Upstream code may have changed"* ]]
    POSIXLY_CORRECT=1 run "$SCRIPT"
    [[ "$output" == *"FAILED - cannot read $FILE"* ]]
}

@test "file missing with the package present warns and exits 1" {
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARNING"* ]]
    [[ "$output" == *"is missing"* ]]
}

@test "file missing with the package absent exits 0 with removal advice" {
    export FAKE_PKG_RC=1
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOT INSTALLED"* ]]
    [[ "$output" == *"99-pve-zfs-large-block-patch"* ]]
}

@test "config-files state with no file exits 0" {
    export FAKE_PKG_STATE=config-files
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOT INSTALLED"* ]]
}

@test "present-but-not-installed states are treated as present" {
    local state
    for state in hold-installed half-installed unpacked half-configured triggers-pending triggers-awaited; do
        FAKE_PKG_STATE="$state" run "$SCRIPT"
        [ "$status" -eq 1 ]
        [[ "$output" == *"WARNING"* ]]
    done
}

@test "a broken dpkg-query is not treated as an absent package" {
    export FAKE_PKG_RC=2
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAILED"* ]]
    [[ "$output" != *"NOT INSTALLED"* ]]
}

@test "dpkg-query output without a separator is rejected" {
    export FAKE_PKG_RAW=installed
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"unparsable"* ]]
    diff "$FIXTURES/u.pm" "$FILE"
}

@test "unknown upstream shape fails loudly and leaves the file alone" {
    printf "my \$cmd = ['zfs', 'send', '-Rpv', '-w'];\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not contain expected pattern"* ]]
    [[ "$output" == *"The known send call was not found, so nothing was patched."* ]]
    [ "$(grep -c -- "-w" "$FILE")" -eq 1 ]
    grep -q "^daemon.err " "$FAKE_SYSLOG"
}

@test "a second send call without -L warns that the known call was patched" {
    printf "my \$cmd = ['zfs', 'send', '-RpvU'];\nmy \$other = ['zfs', 'send', '-Rpvw'];\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARNING - $FILE has another send call without -L: my \$other = ['zfs', 'send', '-Rpvw'];"* ]]
    [[ "$output" == *"The known send call was patched to add -L. To undo, remove /etc/apt/apt.conf.d/99-pve-zfs-large-block-patch, then run apt-get install --reinstall libpve-storage-perl."* ]]
    grep -qF "['zfs', 'send', '-RpvUL']" "$FILE"
}

@test "a second send call without -L next to an already patched one says nothing was patched" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL'];\nmy \$other = ['zfs', 'send', '-Rpvw'];\n" > "$FILE"
    cp "$FILE" "$PATCH_TMP/before"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"The known send call already had -L, so nothing was patched."* ]]
    diff "$PATCH_TMP/before" "$FILE"
}

@test "-L on one send call but not another is a WARNING, not a NOTICE" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL'];\nmy \$other = ['zfs', 'send', '-Rpvw'];\n" > "$FILE"
    package_ships_current_file
    cp "$FILE" "$PATCH_TMP/before"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARNING"* ]]
    [[ "$output" != *"NOTICE"* ]]
    diff "$PATCH_TMP/before" "$FILE"
    grep -q "^daemon.err " "$FAKE_SYSLOG"
}

@test "an unknown send call next to one with -L is a WARNING, not a NOTICE" {
    printf "my \$cmd = ['zfs', 'send', '-Rpv', '-w'];\nmy \$other = ['zfs', 'send', '-RpvwL'];\n" > "$FILE"
    package_ships_current_file
    cp "$FILE" "$PATCH_TMP/before"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not contain expected pattern"* ]]
    [[ "$output" != *"NOTICE"* ]]
    diff "$PATCH_TMP/before" "$FILE"
    grep -q "^daemon.err " "$FAKE_SYSLOG"
}

@test "an unknown send call is not mistaken for Proxmox shipping -L" {
    printf "my \$cmd = ['zfs', 'send', '-Rpv', '-w'];\n" > "$FILE"
    package_ships_current_file
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARNING"* ]]
    [[ "$output" != *"NOTICE"* ]]
}

@test "a package copy whose send call is split over lines is a WARNING, not a NOTICE" {
    printf "my \$cmd = [\n    'zfs', 'send', '-RpvU',\n];\n" > "$FILE"
    package_ships_current_file
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not contain expected pattern"* ]]
    [[ "$output" != *"NOTICE"* ]]
}

@test "-L outside the send call, conditional, or inside another flag does not count" {
    local line
    for line in \
        "my \$cmd = ['zfs', 'send', '-Rpvw']; # TODO add '-L'" \
        "my \$cmd = ['zfs', 'send', # add '-L' here" \
        "my \$cmd = ['zfs', 'send', '-Rpvw']; push @\$log, '-L';" \
        "my \$cmd = ['zfs', 'send', '-RpvU', (\$o ? '-L' : ())];" \
        "my \$cmd = ['zfs', 'send', '-RpvU', \$o ? '-L' : '-v'];" \
        "my \$cmd = ['zfs', 'send', '-RpvU', \$o ? '-v' : '-L'];" \
        "my \$cmd = ['zfs', 'send', '-RpvU', '-L' x !!\$o];" \
        "my \$cmd = ['zfs', 'send', '-Rpvw', '-oLABEL'];"; do
        printf '%s\n' "$line" > "$FILE"
        package_ships_current_file
        run "$SCRIPT"
        [ "$status" -eq 1 ] || { echo "status $status for: $line"; return 1; }
        [[ "$output" == *"does not contain expected pattern"* ]]
    done
}

@test "-L counts next to every zfs send flag that takes no value" {
    local flag
    for flag in D P R S U V b c e h n p s v w; do
        printf "my \$cmd = ['zfs', 'send', '-%sL'];\n" "$flag" > "$FILE"
        package_ships_current_file
        run "$SCRIPT"
        [ "$status" -eq 0 ] || { echo "status $status for: -${flag}L"; return 1; }
        [[ "$output" == *"NOTICE"* ]]
    done
}

@test "the WARNING prints the whole line when it holds a good and a bare send call" {
    local line="my \$cmd = ['zfs', 'send', '-RpvUL']; my \$other = ['zfs', 'send', '-Rpvw'];"
    printf '%s\n' "$line" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARNING - $FILE has another send call without -L: $line"* ]]
}

@test "the WARNING prints only the first bare send call" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL'];\nmy \$b = ['zfs', 'send', '-Rpvw'];\nmy \$c = ['zfs', 'send', '-Rpve'];\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"has another send call without -L: my \$b = "* ]]
    [[ "$output" != *"my \$c = "* ]]
}

@test "a # with no space before it does not start a comment" {
    local prefix
    for prefix in 'my $n = $#list; ' 'foo();# '; do
        printf "%smy \$cmd = ['zfs', 'send', '-RpvU'];\nmy \$cmd = ['zfs', 'send', '-RpvUL'];\n" "$prefix" > "$FILE"
        run "$SCRIPT"
        [ "$status" -eq 0 ]
        [[ "$output" == *"APPLIED"* ]]
        [ "$(grep -cF -- "'-RpvUL']" "$FILE")" -eq 2 ]
    done
}

@test "a comment with a byte that is not UTF-8 is still a comment" {
    printf "# caf\xe9 my \$cmd = ['zfs', 'send', '-RpvU'];\nmy \$cmd = ['zfs', 'send', '-RpvUL'];\n" > "$FILE"
    LC_ALL=C.UTF-8 run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
}

@test "a trailing comment with -L does not make a split send call count" {
    printf "my \$cmd = [\n    'zfs', 'send', '-RpvU',\n]; # was ['zfs', 'send', '-RpvUL']\n" > "$FILE"
    package_ships_current_file
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" != *"NOTICE"* ]]
}

@test "the known call in a comment is neither patched nor taken as patched" {
    local flags
    for flags in -RpvU -RpvUL; do
        printf "# my \$cmd = ['zfs', 'send', '%s'];\nmy \$cmd = [\n    'zfs', 'send', '-RpvU',\n];\n" "$flags" > "$FILE"
        cp "$FILE" "$PATCH_TMP/before"
        run "$SCRIPT"
        [ "$status" -eq 1 ]
        [[ "$output" == *"does not contain expected pattern"* ]]
        diff "$PATCH_TMP/before" "$FILE"
    done
}

@test "the old call commented out above a shipped -L still gives NOTICE" {
    printf "# my \$cmd = ['zfs', 'send', '-RpvU'];\n" > "$FILE"
    cat "$FIXTURES/u-patched.pm" >> "$FILE"
    package_ships_current_file
    cp "$FILE" "$PATCH_TMP/before"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOTICE"* ]]
    diff "$PATCH_TMP/before" "$FILE"
}

@test "a bare send call in a trailing comment gives no WARNING" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL']; # was ['zfs', 'send', '-RpvU']\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
}

@test "patching leaves comments alone" {
    local old="my \$cmd = ['zfs', 'send', '-RpvU'];"
    printf '# %s\n    %s # was %s\n' "$old" "$old" "$old" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(cat "$FILE")" = "$(printf '# %s\n    %s # was %s' "$old" "${old/RpvU/RpvUL}" "$old")" ]
}

@test "a second send call with -L only in a trailing comment is a WARNING" {
    printf "my \$cmd = ['zfs', 'send', '-RpvUL'];\nmy \$other = ['zfs', 'send', '-Rpvw']; # not '-L'\n" > "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"has another send call without -L: my \$other"* ]]
}

@test "a send call in a comment line gives no WARNING" {
    printf "    # was ['zfs', 'send', '-Rpv']\n" > "$FILE"
    cat "$FIXTURES/u.pm" >> "$FILE"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"APPLIED"* ]]
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK - patch already present"* ]]
    package_ships_current_file
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOTICE"* ]]
}

@test "a send call with -L in a comment line does not count as Proxmox shipping -L" {
    printf "# ['zfs', 'send', '-RpvwL']\nmy \$cmd = build_send();\n" > "$FILE"
    package_ships_current_file
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" != *"NOTICE"* ]]
}

@test "a file edited by hand to use --large-block is still a WARNING" {
    seed u.pm
    package_ships_current_file
    printf "my \$cmd = ['zfs', 'send', '-RpvU', '--large-block'];\n" > "$FILE"
    cp "$FILE" "$PATCH_TMP/before"
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WARNING - $FILE does not contain expected pattern."* ]]
    [[ "$output" == *"The known send call was not found, so nothing was patched."* ]]
    diff "$PATCH_TMP/before" "$FILE"
}

@test "failures reach syslog" {
    run "$SCRIPT"
    [ "$status" -eq 1 ]
    grep -q "^daemon.err .*is missing" "$FAKE_SYSLOG"
}

@test "successful runs log nothing to syslog" {
    seed u.pm
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ ! -s "$FAKE_SYSLOG" ]
}
