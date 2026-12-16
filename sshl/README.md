# sshl

Scans a subnet for live hosts and builds a Zellij session with one tab per host. Each tab is split into two panes: a shell on the left and `htop` (or any custom command) on the right. A status bar along the bottom shows the facts for the host you are on: its name, uptime, pending updates and how old those facts are.

Runs on your workstation, not on the homelab nodes themselves.

**Dependencies:** Zellij 0.46 or newer, `nmap`, `fzf`, `flock` and `setsid` (util-linux), `konsole` (or configure your own terminal)

> [!NOTE]
> Key-based SSH auth is strongly recommended. The script opens a session per host automatically, so if you rely on password auth you will need to sign in manually in every pane, which defeats the purpose. If you haven't set up SSH keys yet, `ssh-copy-id user@host` is the quickest way to get there.

## Usage

```bash
cd sshl

# First run: creates config from config.example, then edit it
./sshl

# After config is set up, the first sshl run scans the subnet and pops a
# checklist so you pick which hosts become tabs. Later runs open another
# window on the running session.
./sshl

# End the session and rebuild it from the cache, in the saved tab order
./sshl --rebuild
```

Day-to-day host management (rescan + add, remove, un-ignore) lives inside the session as key bindings rather than CLI flags. See below.

## Inside the session

| Action | What it does |
|--------|--------------|
| `Alt+i` / `Alt+o`, or drag a tab | Moves a host one tab left or right. The new order is saved at once and kept by `--rebuild`. Dragging works with Zellij's own bars only (`zjstatus=zellij:tab-bar` or `zellij:compact-bar`). zjstatus v0.25.0 does not drag tabs, so with the default bar use the keys. |
| `Enter` in a pane whose command exited | Runs it again, so a dropped ssh reconnects in place. |
| `Ctrl+b S` | Scan + filter popup. Each row is tagged CURRENT (already a tab) or NEW (just found by the scan). Tick a CURRENT to close its tab and add the IP to `ignored.cache`. Tick a NEW to add a tab for it. Untouched rows are no-ops. Ignored hosts are hidden. |
| `Ctrl+b I` | Show ignored hosts. Tick to un-ignore (returns them to the next scan as candidates). |
| `Ctrl+b H` | Fuzzy host picker, jumps to the selected tab |
| `Ctrl+b r` | Fetch the facts for the host you are on now. Its window closes once the facts arrive. The status bar's hint says to right-click its pane for this: that menu comes in the next update. |
| Mouse | Click a tab to switch hosts, click a pane to focus it |

`Ctrl+b` is Zellij's tmux mode. sshl gives Zellij its own config file, so these keys exist only in the sshl session. Your other Zellij sessions and your own `~/.config/zellij` are unchanged.

Host facts are fetched with one login per host at a time, once a day, every 5 minutes after a failed fetch, and when you press `Ctrl+b r`.

## Files

| Path | What it holds |
|------|---------------|
| `sshl/config` | Your settings, created from `config.example` |
| `sshl/ips.cache` | Hosts in tab order, one `ip<TAB>name` per line |
| `sshl/ignored.cache` | Hosts a scan never offers again |
| `~/.local/state/sshl/` | The generated Zellij layout and config, one folder per host tab, cached host facts and logs. sshl rewrites these on every run. |

## Status bar

The status bar has two rows, in the colours of the tmux version:

- **Top:** the session name, the host tabs (the active one in orange), the host's address, how many hosts the session has, and the time.
- **Bottom:** the host's name in orange, its uptime, pending updates and how old those facts are, then how many panes have exited (`dead`) and how many terminals are attached (`clients`).

The tmux version's ↻ refresh button is not on the bar, because zjstatus cannot run a command on a click. Use `Ctrl+b r` instead.

Both rows are the [zjstatus](https://github.com/dj95/zjstatus) plugin, v0.25.0, loaded from its release page. The first time it loads, Zellij asks for its permissions in each host's tab: click a status bar row there and press `y`. Zellij remembers the answer after that. To use a copy you downloaded yourself, set `zjstatus=file:/path/to/zjstatus.wasm` in `config`.

## Configuration

Configuration lives in `sshl/config` (created from `config.example` on first run). Per-host overrides for username, tab name, and pane commands are supported. See the comments in `config.example`. A mistake in the file stops sshl at start with the line number.

## Going back to the tmux version

The tmux version is in git history. To run it again, first end the Zellij session, which also stops the watcher that saves the tab order to `ips.cache` (use your `session_name`):

```bash
zellij delete-session --force homelab
```

Then restore the files:

```bash
git checkout 43685d8 -- sshl
```

This restores every sshl file as it was before the move to Zellij. Your `config`, `ips.cache` and `ignored.cache` keep working with it, but first delete any `terminal_exec=` or `zjstatus=` lines, which it warns about, and set `layout=` back to a tmux layout such as `even-horizontal`.
