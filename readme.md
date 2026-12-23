# Tailscale on Steam Deck and Steam Machine

**Already using [tailscale-dev/deck-tailscale](https://github.com/tailscale-dev/deck-tailscale)?** Choose [local repair](#repair-in-place) or [repair over Tailscale SSH](#repair-over-tailscale-ssh). Leave the existing installation and login in place. For a new device, follow [Fresh install](#fresh-install).

## What this fork changes

Both installers use Tailscale’s official x86-64 Linux binaries and keep them in persistent storage on SteamOS. This fork changes how systemd starts Tailscale so its built-in updater can find and replace both executables.

| Behavior | Upstream at [4691bb2](https://github.com/tailscale-dev/deck-tailscale/commit/4691bb20d492ae9b2f5121c3eaf6e2dc1950e73f) | This fork |
| --- | --- | --- |
| Files on disk | `/opt/tailscale` | Same directory, also mounted at `/usr/local/bin` |
| Running daemon | [`/opt/tailscale/tailscaled`](https://github.com/tailscale-dev/deck-tailscale/blob/4691bb20d492ae9b2f5121c3eaf6e2dc1950e73f/override.conf#L5) | [`/usr/local/bin/tailscaled`](override.conf) |
| Manual update | Run `sudo /opt/tailscale/tailscale update` | Run `sudo /usr/local/bin/tailscale update` |
| Automatic and remote updates | The launcher can fail to find the CLI even with auto-update enabled | Both the daemon and its separate updater see the CLI at the expected path |
| Existing device | Rerunning upstream restores the original layout | `repair` migrates in place and keeps the device identity and sets a missing [local operator](#local-operator) to `deck` |

The symptom this addresses is `tailscale executable not found in expected place`. A saved `Apply: true` means you opted in. It does not tell you whether an update succeeded. See [why this layout works](#why-this-layout-works) and [the source revisions](#source-revisions).

## Before installing

Use a local Desktop Mode terminal for installation and removal. For remote repair, follow the [detached procedure](#repair-over-tailscale-ssh) so the installer survives the SSH disconnect. You need sudo, curl, jq, systemd, a writable persistent `/opt`, and an **empty, existing `/usr/local/bin`** on the first install **or migration from upstream**. Check these on each device.

```sh
findmnt -T /opt
ls -la /usr/local/bin
```

After migration, seeing the Tailscale binaries there is expected. The installer refuses to cover existing tools or another mount. While installed, **anything you write to `/usr/local/bin` goes into `/opt/tailscale`**. Reserve this directory for Tailscale. If you already use it for other software, do not use this layout.

If systemd finds a different `tailscaled.service` or a legacy system extension under `/var/lib/extensions/tailscale`, the installer stops before changing files. Use the original installation method to manage those installations. You can check which unit is active with `systemctl show -p FragmentPath tailscaled.service`. The upstream Deck installer and this fork use `/etc/systemd/system/tailscaled.service`.

## Local operator

The [upstream Steam Deck setup](https://github.com/tailscale-dev/deck-tailscale#installing-tailscale) recommends `--operator=deck` at sign-in. This fork applies the same default on install and repair when the local `deck` account exists and the active profile has no operator. It keeps any existing operator. Uninstall leaves the saved profile intact.

**This gives all programs running as `deck` permission to manage local Tailscale settings without sudo**, including connecting and disconnecting. This is separate from Tailscale SSH login rules and Linux sudo access. To leave the current operator setting untouched, even when empty, append `--keep-operator` to the install or repair command. For fresh sign-in with that option, omit `--operator=deck` from the login command too.

If you already installed the fork and only need to grant this permission, check the current operator first. If it is unset and you want `deck`, run the second command. No reinstall or restart is needed.

```sh
sudo /usr/local/bin/tailscale debug prefs | jq .OperatorUser
sudo /usr/local/bin/tailscale set --operator=deck
```

## Get the installer

Use the commands below from the **fork’s checkout**. Cloning into a separate directory lets you keep an existing upstream checkout. Running the original installer again will restore its `/opt` startup path.

```sh
git clone https://github.com/bcomnes/deck-tailscale.git ~/deck-tailscale-native
cd ~/deck-tailscale-native
less tailscale.sh
```

| Situation | Local command |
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

Skip uninstall and leave the device signed in. In a local Desktop Mode terminal, [get the installer](#get-the-installer) and run

```sh
sudo bash tailscale.sh repair
```

Repair targets the SteamOS `/opt/tailscale` layout from deck-tailscale and this fork. Package-manager installs and custom Linux services are outside its scope. It downloads the current stable release, verifies its checksum, refreshes both binaries and systemd files, rebuilds the SteamOS keep list, and restarts the daemon. It checks that the process is running from `/usr/local/bin/tailscaled`. Repair refuses a fresh device or an unrecognized installation.

The existing state in `/var/lib/tailscale` holds the login and profile preferences. Repair sets a [missing operator](#local-operator) with `tailscale set` unless you pass `--keep-operator`. It preserves the login, SSH and update preferences, existing `/etc/default/tailscaled` settings and earlier override backups. It saves a differing override alongside the original as `override.conf.bak` or a uniquely named backup. Review custom overrides before reapplying any settings. Do not restore the old executable path.

### Repair over Tailscale SSH

Use this option when Tailscale SSH already works and you can run `sudo` as `deck`. **Have local access available** in case Tailscale fails to restart. The repair replaces the binaries and restarts the daemon, which disconnects Tailscale SSH sessions.

From your client, connect to the device. Replace `steamdeck` with `steammachine` or its actual tailnet name throughout.

```sh
ssh deck@steamdeck
```

On the SteamOS device, [check the prerequisites](#before-installing) and [clone the fork](#get-the-installer) if needed. Run the following **instead of the local repair command**.

```sh
cd ~/deck-tailscale-native
sudo systemd-run --unit=tailscale-repair \
  /usr/bin/bash "$PWD/tailscale.sh" repair
```

Enter the device’s sudo password. `Running as unit: tailscale-repair.service` confirms that systemd launched a temporary service. It runs independently of your shell and does not schedule future repairs. SSH may exit with status 255 when the daemon restarts. The disconnect alone does not tell you whether repair succeeded.

Wait about 30 seconds, then reconnect from your client.

```sh
ssh deck@steamdeck
```

On the device, check the latest repair log and your saved preferences.

```sh
journalctl -b -u tailscale-repair.service --no-pager -n 30
sudo /usr/local/bin/tailscale debug prefs | jq '{OperatorUser, RunSSH, AutoUpdate}'
```

Look for `Tailscale is running` followed by `tailscale-repair.service: Deactivated successfully.` Check that `RunSSH` is true and the update settings match your previous choices. If you cannot reconnect, use the local terminal to read the repair log and run `journalctl -b -u usr-local-bin.mount -u tailscaled.service --no-pager`.

Once the repair succeeds, [verify the mount and daemon](#verify-after-a-reboot-or-steamos-update). When ready to interrupt the device, run `sudo systemctl reboot`, reconnect and repeat those checks.

## Automatic and remote updates

- **Automatic** updates follow the active profile’s preferences and Tailscale’s schedule.
- **Remote** updates start with a request from Tailscale’s control plane. Both paths use the same native launcher.
- **Manual** updates run the CLI directly. They can succeed even when the launcher cannot locate the CLI.

Repair preserves the current profile's preference. To opt in on either a new or existing installation, run

```sh
sudo /usr/local/bin/tailscale set --update-check=true --auto-update=true
sudo /usr/local/bin/tailscale debug prefs | jq .AutoUpdate
```

Both `Check` and `Apply` should be true. Tailscale controls update scheduling. Its [remote update handler](https://github.com/tailscale/tailscale/blob/bd219a1824803eebe7d61aa7454d94c684f2d22d/feature/clientupdate/clientupdate.go#L251-L306) can defer updates during active Tailscale SSH sessions. Disconnect them before testing a remote rollout.

To check for an update or run it manually, use

```sh
sudo /usr/local/bin/tailscale update --dry-run
sudo /usr/local/bin/tailscale update
```

Updating Tailscale changes the binaries. To apply changes to this fork’s service and mount files, run `git pull --ff-only` in the fork’s clone, review the changes, then repeat the [local](#repair-in-place) or [remote](#repair-over-tailscale-ssh) repair procedure.

## Verify after a reboot or SteamOS update

```sh
systemctl is-active usr-local-bin.mount tailscaled.service
findmnt --mountpoint /usr/local/bin
sudo readlink /proc/$(systemctl show -p MainPID --value tailscaled)/exe
/usr/local/bin/tailscale version
journalctl -u tailscaled -b --no-pager | grep -iE 'c2n:|auto-update|update attempt'
```

Expect two active units and the executable path `/usr/local/bin/tailscaled`. The service checks the bind before starting and runs cleanup from the persistent path even if the mount fails. A disabled or skipped mount can mean the image now includes files in `/usr/local/bin`. Inspect the directory and the mount journal before making changes. Avoid deleting files to force a mount.

## Why this layout works

[Tailscale's launcher](https://github.com/tailscale/tailscale/blob/bd219a1824803eebe7d61aa7454d94c684f2d22d/feature/clientupdate/clientupdate.go#L330-L428) checks the daemon's real path and looks for a matching CLI. Running from `/opt/tailscale` directly fails that check. A symlink resolves back to the original path. A service-private mount would leave the separate `systemd-run` updater without the CLI.

The service pulls in `usr-local-bin.mount` at boot. This system-wide directory bind lets both processes see the same writable binaries, including when the updater replaces them by rename. SteamOS's additional keep list covers the unit files, override, defaults, profile and boot link. The root image stays intact. No timer, custom updater, or second Tailscale identity is needed.

## Uninstall

Run this locally from the fork's clone, even if you installed with upstream.

```sh
sudo bash tailscale.sh uninstall
```

The original `sudo bash uninstall.sh` entry point also works. Removal stops and disables the service, unmounts the fork's bind mount if present and removes the binaries, units, override, stock PATH script and keep list. Repeating it is safe. It retains login state, `/etc/default/tailscaled`, override backups and unrelated files. It does not revoke the device from your tailnet. Any other software using Tailscale will lose tailnet connectivity.

## Source revisions

| Repository | Commit and role |
| --- | --- |
| [tailscale-dev/deck-tailscale](https://github.com/tailscale-dev/deck-tailscale) | [`dee3fec`](https://github.com/tailscale-dev/deck-tailscale/commit/dee3fecb400d68cc4e5968d9ea0d9bf8f66923ec) introduced the persistent `/opt` layout. [`4691bb2`](https://github.com/tailscale-dev/deck-tailscale/commit/4691bb20d492ae9b2f5121c3eaf6e2dc1950e73f) is the fork point and the exact upstream installer CI runs for migration tests. |
| [tailscale/tailscale](https://github.com/tailscale/tailscale) | The launcher in [v1.104.7 (`cbc74fe`)](https://github.com/tailscale/tailscale/blob/cbc74fe48ef1b1649f69a4d9a602319427e25102/feature/clientupdate/clientupdate.go#L330-L374) and [v1.106.6 (`bd219a1`)](https://github.com/tailscale/tailscale/blob/bd219a1824803eebe7d61aa7454d94c684f2d22d/feature/clientupdate/clientupdate.go#L330-L374) recognizes `/usr/local/bin`. These are reference versions. The installer fetches the current stable release. |
| [bcomnes/deck-tailscale](https://github.com/bcomnes/deck-tailscale) | [`ed82fec`](https://github.com/bcomnes/deck-tailscale/commit/ed82fecb89e0542d2715f2152438ad1049d13012) added the bind mount. [`01cfca8`](https://github.com/bcomnes/deck-tailscale/commit/01cfca805bf418894b89a98a5a177a18e7411f2f) added install, repair and uninstall. [`9515919`](https://github.com/bcomnes/deck-tailscale/commit/95159199b26bea9d6541bc3e13e134e642a3daab) added missing mount unit recovery and checks for unrelated installations. |

## Testing

We tested [revision `70a343d`](https://github.com/bcomnes/deck-tailscale/commit/70a343d6573af249498a6eccfc0dbec5ec70e970) on both devices using the detached SSH procedure above.

| Device | In-place repair | After reboot |
| --- | --- | --- |
| Steam Machine | Upgraded 1.104.7 to 1.106.6 and reconnected over Tailscale SSH | Verified the mount, daemon path, SSH and auto-update settings |
| Steam Deck | Migrated the existing 1.106.6 installation and reconnected over Tailscale SSH | Pending verification |

These repairs ran the installer over SSH. A remote update initiated by Tailscale’s control plane is a separate operation.

The [Linux integration test](test/native.sh) uses a disposable systemd container with read-only `/usr`, a masked `usr-local.mount` and a userspace Tailscale daemon. It covers fresh installation, operator permissions, opt-out, preservation of another operator, migration from upstream, repair of missing files and removal of either layout.

The [verified run](https://github.com/bcomnes/deck-tailscale/actions/runs/51211965932) also ran the native updater in a transient systemd unit and checked the binaries after restart. It did not join a tailnet. A live control-plane request and persistence across a SteamOS image upgrade still need device testing.
