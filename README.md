# homelab-scripts

A collection of scripts I use to monitor and automate tasks in my homelab environment.

## Scripts

### [sshl](sshl/README.md)

Runs on your workstation. Scans a subnet for hosts and opens a [kitty](https://sw.kovidgoyal.net/kitty/) window with a tab for each: a shell that keeps running inside tmux on the host, and `htop`.

### [pve-zfs-large-block-patch](pve-zfs-large-block-patch/README.md)

Runs on a Proxmox VE node. Keeps the `-L` (`--large-block`) flag on `zfs send` after Proxmox package updates, which otherwise revert the patch and break replication chains for datasets with `recordsize > 128K`.

## Contributing

If something isn't working, feel free to [open an issue](https://github.com/jaredglaser/homelab-scripts/issues) and I'll take a look. PRs are also welcome.
