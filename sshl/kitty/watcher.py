# Saves the tab order to ips.cache when a tab moves, and closes a way for a
# host to open tabs.
import fcntl
import os
import sys

from kitty.window import Window

saved = None

# With this escape code a program on a host opens your editor in a new tab, on a
# file of its own. kitty has no setting for it, and allow_remote_control does not cover it.
Window.handle_remote_edit = lambda self, msg: None


def host_of(tab):
    for window in tab:
        argv = window.child.argv
        if os.path.basename(argv[0]) == 'sshl-pane.sh':
            return argv[2]


def on_tab_bar_dirty(boss, window, data):
    global saved
    tabs = [host_of(tab) for tm in boss.os_window_map.values() for tab in tm]
    order = [host for host in tabs if host]
    if order != saved:
        try:
            save(order)
            saved = order
        except OSError as e:
            print('sshl: could not save the tab order:', e, file=sys.stderr)


def save(order):
    cache = os.environ['SSHL_CACHE']
    with open(os.environ['SSHL_LOCK'], 'w') as lock:
        # kitty stands still while this runs, so no waiting for the lock. The
        # order is saved with the next change to the tab bar instead.
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with open(cache) as f:
            old = f.read().splitlines()
        lines = {line.partition('\t')[0].strip(): line for line in old}
        # Open hosts trade places among themselves. Every other line stays
        # where it is, so closing tabs does not change the order.
        moved = iter([lines[host] for host in order if host in lines])
        new = [next(moved, line) if line.partition('\t')[0].strip() in order else line for line in old]
        if sorted(new) == sorted(old) and new != old:
            with open(cache + '.tmp', 'w') as f:
                f.write('\n'.join(new) + '\n')
            os.replace(cache + '.tmp', cache)
