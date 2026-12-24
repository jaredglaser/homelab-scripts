# Saves the tab order to ips.cache when a tab moves.
import fcntl
import os
import sys

from kitty.fast_data_types import add_timer

saved = None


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
        except BlockingIOError:
            add_timer(lambda _: on_tab_bar_dirty(boss, window, data), 0.5, False)
        except OSError as e:
            print('sshl: could not save the tab order:', e, file=sys.stderr)


def save(order):
    cache = os.environ['SSHL_CACHE']
    with open(os.environ['SSHL_LOCK'], 'w') as lock:
        # kitty stands still while this runs, so it tries again later instead of waiting.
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
