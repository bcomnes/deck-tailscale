# Tailscale on Steam Deck and Steam Machine

This fork of [deck-tailscale](https://github.com/tailscale-dev/deck-tailscale) runs the official x86-64 Linux binaries on SteamOS. It gives Tailscale's native automatic and remote updater a supported executable path while keeping the files on persistent storage.

## Before installing

Use a local Desktop Mode terminal. Restarting Tailscale can disconnect remote sessions. You need sudo, curl, jq, systemd, a writable persistent `/opt`, and an **empty, existing `/usr/local/bin`** on the first install. Check these on each device.

```sh
findmnt -T /opt
ls -la /usr/local/bin
```

The installer refuses to cover existing tools or another mount. While installed, **anything you write to `/usr/local/bin` goes into `/opt/tailscale`**. Reserve this directory for Tailscale. If you already use it for other software, do not use this layout.

## Get the installer

Use this fork for all three operations, including repairs of the [official Steam Deck installer](https://github.com/tailscale-dev/deck-tailscale). On each device, clone it once or pull the latest changes in an existing clone of this fork.

```sh
git clone https://github.com/bcomnes/deck-tailscale.git ~/deck-tailscale-native
cd ~/deck-tailscale-native
less tailscale.sh
```

| Situation | Command |
| --- | --- |
| New device | `sudo bash tailscale.sh install` |
| Official deck-tailscale install or a damaged install from this fork | `sudo bash tailscale.sh repair` |
| Remove either installation | `sudo bash tailscale.sh uninstall` |

Running `sudo bash tailscale.sh` without arguments detects whether to install or repair. Repeating `install` on a recognized installation also repairs it.

### Fresh install

```sh
sudo bash tailscale.sh install
sudo /usr/local/bin/tailscale up --qr --operator=deck
```

Sign in using the QR code. Add `--ssh` to the second command only if you want Tailscale SSH. See [automatic and remote updates](#automatic-and-remote-updates) to opt in.

### Repair in place

Skip uninstall and leave the device signed in. From this fork's clone, run

```sh
sudo bash tailscale.sh repair
```

Repair recognizes the upstream `/opt/tailscale` layout and this fork. It downloads the current stable release, verifies its checksum, refreshes both binaries and systemd files, rebuilds the SteamOS keep list, and restarts the daemon. It checks that the process is running from `/usr/local/bin/tailscaled`. Repair refuses a fresh device or an unrecognized installation.

The existing state in `/var/lib/tailscale` holds the login and profile preferences. Repair keeps that state, existing `/etc/default/tailscaled` settings and earlier override backups. It saves a differing override alongside the original as `override.conf.bak` or a uniquely named backup. Review custom overrides before reapplying any settings. Do not restore the old executable path.

## Automatic and remote updates

The installer preserves the current profile's preference. To opt in on either a new or existing installation, run

```sh
sudo /usr/local/bin/tailscale set --update-check=true --auto-update=true
sudo /usr/local/bin/tailscale debug prefs | jq .AutoUpdate
```

Both `Check` and `Apply` should be true. Tailscale controls update scheduling. Its [remote update handler](https://github.com/tailscale/tailscale/blob/v1.106.6/feature/clientupdate/clientupdate.go#L251-L306) can defer updates during active Tailscale SSH sessions. Disconnect them before testing a remote rollout.

To check for an update or run it manually, use

```sh
sudo /usr/local/bin/tailscale update --dry-run
sudo /usr/local/bin/tailscale update
```

For changes to the installer itself, run `git pull --ff-only` in the clone, review the changes, and rerun `sudo bash tailscale.sh`.

## Verify after a reboot or SteamOS update

```sh
systemctl is-active usr-local-bin.mount tailscaled.service
findmnt --mountpoint /usr/local/bin
sudo readlink /proc/$(systemctl show -p MainPID --value tailscaled)/exe
/usr/local/bin/tailscale version
journalctl -u tailscaled -b --no-pager | grep -iE 'c2n:|auto-update|update attempt'
```

Expect two active units and the executable path `/usr/local/bin/tailscaled`. A disabled or skipped mount can mean the image now includes files in `/usr/local/bin`. Inspect the directory and the mount journal before making changes. Avoid deleting files to force a mount.

## Why this layout works

[Tailscale's launcher](https://github.com/tailscale/tailscale/blob/v1.106.6/feature/clientupdate/clientupdate.go#L330-L428) checks the daemon's real path and looks for a matching CLI. Running from `/opt/tailscale` directly fails that check. A symlink resolves back to the original path. A service-private mount would leave the separate `systemd-run` updater without the CLI.

The service pulls in `usr-local-bin.mount` at boot. This system-wide directory bind lets both processes see the same writable binaries, including when the updater replaces them by rename. SteamOS's additional keep list covers the unit files, override, defaults, profile and boot link. The root image stays intact. No timer, custom updater, or second Tailscale identity is needed.

## Uninstall

Run this locally from the fork's clone, even if you installed with upstream.

```sh
sudo bash tailscale.sh uninstall
```

The original `sudo bash uninstall.sh` entry point also works. Removal stops and disables the service, unmounts the fork's bind mount if present and removes the binaries, units, override, stock PATH script and keep list. Repeating it is safe. It retains login state, `/etc/default/tailscaled`, override backups and unrelated files. It does not revoke the device from your tailnet. Any other software using Tailscale will lose tailnet connectivity.

## Testing

The Linux workflow uses a disposable systemd container with a read-only `/usr/local`, a masked `usr-local.mount` and a userspace Tailscale daemon. It runs the [pinned upstream installer](https://github.com/tailscale-dev/deck-tailscale/commit/4691bb20d492ae9b2f5121c3eaf6e2dc1950e73f) for migration and removal tests. It tests the native update command in a transient systemd unit without signing into a tailnet. A live control-plane request and a SteamOS image upgrade still need device testing.
