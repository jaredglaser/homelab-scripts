# sshl

One window with a tab for each of your hosts: a shell on the left, `htop` on the right. Each shell runs inside tmux on its host, so it survives a closed window, a dropped connection or a crash of your PC.

Runs on your workstation, not on the hosts.

## Install

On your PC: `ssh`, `nmap`, `fzf` 0.40 or newer, and [kitty](https://sw.kovidgoyal.net/kitty/binary/) 0.51 or newer. On the hosts: `tmux`, and `htop` for the right pane. Set up SSH keys first (`ssh-copy-id user@host`), or you type a password in every pane.

## First run

```bash
cd sshl
./sshl    # creates the file config. Set subnet= in it.
./sshl    # scans the subnet, asks which hosts get a tab, opens the window
```

After that, `./sshl` opens the same hosts, or brings up the window if it is open. `config` also takes a user, a name and commands per host. `config.example` explains them.

## Keys

Press them, or click them at the bottom of the window.

| Key | Action |
|---|---|
| `Ctrl+Shift+K` | List every key. In the list, `kitty_mod` means `Ctrl+Shift` |
| `Ctrl+Shift+J` | Jump to a host |
| `Ctrl+Shift+S` | Scan for hosts. Tick the ones that get a tab |
| `Ctrl+Shift+I` | Show ignored hosts, the ones you unticked |
| `Ctrl+Shift+R` | Reconnect this pane |

Drag a tab to move it. A tab dropped outside the bar becomes a window of its own. Drag it back to the bar to return it. The mouse wheel scrolls, and the first key you press after that only returns to the prompt. In a red tab that key is also typed. Dragging over text copies it.

The line above a shell shows how many package updates the host has waiting. They are counted when the shell connects, once a day at most.

Closing the window or unticking a host ends nothing on the host. Type `exit` to end a shell.

## What a red tab means

The host has no tmux, or tmux could not start. You get a plain shell, and closing the window or losing the connection ends it and whatever runs in it. Install tmux on the host, then press `Ctrl+Shift+R` in that shell.

## Going back to the old version

Close the window, then in this repository:

```bash
git checkout 43685d8
```

The old version uses tmux and konsole on your PC, and the same `config` and hosts. `git checkout main` returns to this one. Shells that still run on a host end with `tmux -L sshl kill-server` there.
