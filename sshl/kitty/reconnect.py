# Ctrl+Shift+R. Signals the pane's sshl-pane.sh, which outlives whatever program runs in it.
import os
import signal

from kittens.tui.handler import result_handler


def main(args):
    pass


@result_handler(no_ui=True)
def handle_result(args, answer, target_window_id, boss):
    child = boss.window_id_map[target_window_id].child
    if os.path.basename(child.argv[0]) == 'sshl-pane.sh' and child.pid:
        os.kill(child.pid, signal.SIGUSR2)
