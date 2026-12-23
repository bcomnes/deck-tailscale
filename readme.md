# Tailscale on Steam Deck and Steam Machine

This fork of [deck-tailscale](https://github.com/tailscale-dev/deck-tailscale) runs the official x86-64 Linux binaries on SteamOS. It gives Tailscale's native automatic and remote updater a supported executable path while keeping the files on persistent storage.

## Before installing

Use a local Desktop Mode terminal. Restarting Tailscale can disconnect remote sessions. You need sudo, curl, jq, systemd, a writable persistent `/opt`, and an **empty, existing `/usr/local/bin`** on the first install. Check these on each device.

```sh
findmnt -T /opt
ls -la /usr/local/bin
```

The installer refuses to cover existing tools or another mount. While installed, **anything you write to `/usr/local/bin` goes into `/opt/tailscale`**. Reserve this directory for Tailscale. If you already use it for other software, do not use this layout.

## Install or migrate from upstream

```sh
git clone https://github.com/bcomnes/deck-tailscale.git ~/deck-tailscale-native
cd ~/deck-tailscale-native
less tailscale.sh
sudo bash tailscale.sh
```

For an existing installation, keep your login. The installer leaves `/var/lib/tailscale/tailscaled.state` and existing `/etc/default/tailscaled` settings alone. It replaces the service override and saves a differing previous override as `override.conf.bak`.

On a **new** device, sign in with the QR code. Add `--ssh` only if you want Tailscale SSH.

```sh
sudo /usr/local/bin/tailscale up --qr --operator=deck
```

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

From the clone, run `sudo bash uninstall.sh` locally. This stops Tailscale, removes the mount and managed files, and retains login state, any override backup and unrelated files in `/opt/tailscale`. It does not revoke the device from your tailnet.

## Testing

The Linux workflow uses a disposable systemd container with a read-only `/usr/local`, a masked `usr-local.mount` and a userspace Tailscale daemon. It tests the native update command in a transient systemd unit without signing into a tailnet. A live control-plane request and a SteamOS image upgrade still need device testing.
