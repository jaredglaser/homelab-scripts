# sshl

Scans a subnet for live hosts and builds a Zellij session with one tab per host. Each tab is split into two panes: a shell on the left and `htop` (or any custom command) on the right. A status bar along the top shows the facts for the host you are on: its name, uptime, pending updates and how old those facts are.

Runs on your workstation, not on the homelab nodes themselves.

**Dependencies:** Zellij 0.46 or newer, `nmap`, `flock` and `setsid` (util-linux), `konsole` (or configure your own terminal)

> [!NOTE]
> Key-based SSH auth is strongly recommended. The script opens a session per host automatically, so if you rely on password auth you will need to sign in manually in every pane, which defeats the purpose. If you haven't set up SSH keys yet, `ssh-copy-id user@host` is the quickest way to get there.

## Usage

```bash
cd sshl

# First run: creates config from config.example, then edit it
./sshl

# After config is set up, the first sshl run scans the subnet and gives
# every host it finds a tab. Ctrl+b S in the session removes any you do
# not want. Later runs open another window on the running session.
./sshl

# End the session and rebuild it from the cache, in the saved tab order
./sshl --rebuild
```

Day-to-day host management (rescan + add, remove, un-ignore) lives inside the session, on keys and the right-click menu, rather than CLI flags. See below.

## Inside the session

| Action | What it does |
|--------|--------------|
| `Alt+i` / `Alt+o`, or drag a tab | Moves a host one tab left or right. The new order is saved at once and kept by `--rebuild`. Dragging works with Zellij's own bars only (`zjstatus=zellij:tab-bar` or `zellij:compact-bar`). zjstatus v0.25.0 does not drag tabs, so with the default bar use the keys. |
| `Enter` in a pane whose command exited | Runs it again, so a dropped ssh reconnects in place. |
| `Ctrl+b S` | Scans the subnet and opens a list of hosts. Hosts that have a tab come ticked, new ones are marked (new), and a saved host whose tab you closed is marked (no tab). The ticked hosts are the ones that get a tab: untick a host to close its tab and add it to `ignored.cache`, tick a new or (no tab) host to open its tab. A (no tab) host left unticked stays saved, so `sshl --rebuild` brings its tab back. Ignored hosts are left out. A corner notice says when the scan found no new hosts. |
| `Ctrl+b I` | Lists ignored hosts. Tick one to return it to the next scan. |
| `Ctrl+b H` | Lists the host tabs. Pick one to go to it. |
| `Ctrl+b R` | Reconnects the host you are on: runs again each of its panes whose command exited. |
| `Ctrl+b r` | Fetches the facts for the host you are on now. Its window closes once the facts arrive. |
| Right-click a pane | The menu starts with Reconnect host and Refresh facts for that pane's host, then Scan for hosts, Ignored hosts and Jump to host. |
| Right-click the bar | Scan for hosts, Ignored hosts and Jump to host, with Zellij's own bars only. zjstatus v0.25.0 opens no menu, so with the default bar use a pane's menu. |
| Mouse | Click a tab to switch hosts, click a pane to focus it. |

When a host's ssh exits, a notice in the bottom right corner names it for 10 seconds, also when its tab is not the one you are looking at.

The lists are Zellij's own prompts: arrow keys move, `Space` ticks, `Enter` accepts and `Esc` cancels with no change.

`Ctrl+b` is Zellij's tmux mode. sshl gives Zellij its own config file, so these keys and menu items exist only in the sshl session. Your other Zellij sessions and your own `~/.config/zellij` are unchanged.

Host facts are fetched with one login per host at a time, once a day, every 5 minutes after a failed fetch, and when you press `Ctrl+b r` or pick Refresh facts.

## Files

| Path | What it holds |
|------|---------------|
| `sshl/config` | Your settings, created from `config.example` |
| `sshl/ips.cache` | Hosts in tab order, one `ip<TAB>name` per line |
| `sshl/ignored.cache` | Hosts a scan never offers again |
| `~/.local/state/sshl/` | The generated Zellij layout and config, one folder per host tab, cached host facts and logs. sshl rewrites these on every run. |

## Status bar

The status bar has two rows across the top, in the colours and order of the tmux version:

- **Top:** the session name, the host tabs (the active one in orange), the host's address, how many hosts the session has, and the time.
- **Second:** the ☰ menu button, then the host's name in orange, its uptime, pending updates and how old those facts are, then how many panes have exited (`dead`) and how many terminals are attached (`clients`).

Click ☰ menu to open the right-click menu of the pane you were in, with Reconnect host and Refresh facts at the top. It stands in for the tmux version's ↻ refresh button. `Ctrl+b r` refreshes the facts too. The menu opens at the top left of that pane, just under the button when the left pane is the one you were in. Zellij has no way to open it anywhere else.

The second row is an ordinary pane, because zjstatus cannot run anything on a click, and it keeps a blank line under it, because Zellij draws a border line over the row above the host panes. The click that focuses a pane also reaches it (`mouse_click_through`), as in tmux, so a click in a pane you were not in also goes to its program.

A new pane, or one you tile again with Make tiled, splits the largest pane on the tab, not the one you were last in (`stacked_resize false`). Otherwise Zellij could split the facts row.

The top row is the [zjstatus](https://github.com/dj95/zjstatus) plugin, v0.25.0, loaded from its release page. The first time it loads, Zellij asks for its permissions in each host's tab: click the top row there and press `y`. Zellij remembers the answer after that. To use a copy you downloaded yourself, set `zjstatus=file:/path/to/zjstatus.wasm` in `config`.

## Configuration

Configuration lives in `sshl/config` (created from `config.example` on first run). Per-host overrides for username, tab name, and pane commands are supported. See the comments in `config.example`. A mistake in the file stops sshl at start with the line number.

## Going back to the tmux version

The tmux version is in git history. It needs `fzf`, which this version does not. To run it again, first end the Zellij session, which also stops the watcher that saves the tab order to `ips.cache` and sends the drop notices (use your `session_name`):

```bash
zellij delete-session --force homelab
```

Then restore the files:

```bash
git checkout 43685d8 -- sshl
```

This restores every sshl file as it was before the move to Zellij. Your `config`, `ips.cache` and `ignored.cache` keep working with it, but first delete any `terminal_exec=` or `zjstatus=` lines, which it warns about, and set `layout=` back to a tmux layout such as `even-horizontal`.
