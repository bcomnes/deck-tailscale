#!/usr/bin/env bash
set -euo pipefail
umask 022

[[ $EUID == 0 ]] || { echo "Run with sudo." >&2; exit 1; }
repo=$(cd -- "$(dirname -- "$0")" && pwd)
cd "$repo"
for file in override.conf usr-local-bin.mount; do
    [[ -f $file ]] || { echo "Missing $file. Use a complete checkout." >&2; exit 1; }
done
units=/etc/systemd/system
mount_unit=$units/usr-local-bin.mount
# A global bind is needed because the updater starts in a separate systemd unit.
# Never hide a user's tools or take over a different mount.
[[ -d /usr/local/bin && ! -L /usr/local/bin ]] || { echo "Expected /usr/local/bin directory." >&2; exit 1; }
if [[ -e $mount_unit || -L $mount_unit ]]; then
    grep -Fxq 'What=/opt/tailscale' "$mount_unit" || { echo "Existing $mount_unit is unrelated." >&2; exit 1; }
elif systemctl cat usr-local-bin.mount &>/dev/null; then
    echo "An existing unit manages /usr/local/bin." >&2
    exit 1
fi
if mountpoint -q /usr/local/bin; then
    [[ -f $mount_unit && /usr/local/bin -ef /opt/tailscale ]] || { echo "Unrelated mount at /usr/local/bin." >&2; exit 1; }
else
    contents=$(ls -A /usr/local/bin)
    [[ -z $contents ]] || { echo "Refusing to hide files in /usr/local/bin." >&2; exit 1; }
fi

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
base=https://pkgs.tailscale.com/stable
tarball=$(curl -fsSL "$base/?mode=json" | jq -er .Tarballs.amd64)
[[ $tarball =~ ^tailscale_[0-9]+\.[0-9]+\.[0-9]+_amd64\.tgz$ ]] || { echo "Invalid release name." >&2; exit 1; }
echo "Downloading $tarball"
curl -fsSL "$base/$tarball" -o "$dir/tailscale.tgz"
digest=$(curl -fsSL "$base/$tarball.sha256")
[[ $digest =~ ^[a-f0-9]{64}$ ]] || { echo "Missing release checksum." >&2; exit 1; }
echo "$digest  $dir/tailscale.tgz" | sha256sum -c -
tar xzf "$dir/tailscale.tgz" -C "$dir"
src=$dir/${tarball%.tgz}
for file in tailscale tailscaled systemd/tailscaled.{service,defaults}; do
    [[ -s $src/$file ]] || { echo "Missing $file in release." >&2; exit 1; }
done

# Use the persistent SteamOS mount. These files will run as root.
for path in /opt /opt/tailscale; do
    [[ ! -L $path ]] || { echo "Unexpected symlink at $path." >&2; exit 1; }
    if [[ -e $path ]]; then
        [[ $(stat -c %u "$path") == 0 && $((8#$(stat -c %a "$path") & 022)) == 0 ]] || {
            echo "Unsafe owner or permissions on $path." >&2; exit 1;
        }
    fi
done
# Only expose the two vendor binaries on the system-wide executable path.
if [[ -d /opt/tailscale && ! -f $mount_unit ]]; then
    extra=$(find /opt/tailscale -mindepth 1 -maxdepth 1 ! -name tailscale ! -name tailscaled -print -quit)
    [[ -z $extra ]] || { echo "Unexpected file in /opt/tailscale: $extra" >&2; exit 1; }
fi
mkdir -p /opt/tailscale
exec 9</opt/tailscale
flock -n 9 || { echo "Another installation or update is running." >&2; exit 1; }

# Replace files by rename so the running daemon survives until the last step.
for binary in tailscale tailscaled; do
    install -m 755 "$src/$binary" "/opt/tailscale/.$binary.install"
    mv -fT "/opt/tailscale/.$binary.install" "/opt/tailscale/$binary"
done
install -m 644 usr-local-bin.mount "$mount_unit"
dropin=$units/tailscaled.service.d
mkdir -p "$dropin" /etc/{default,profile.d,atomic-update.conf.d}
if [[ ! -e /etc/profile.d/tailscale.sh ]]; then
    # shellcheck disable=SC2016 # Expand PATH at login.
    echo 'PATH="$PATH:/opt/tailscale"' > /etc/profile.d/tailscale.sh
fi
if [[ ! -e /etc/default/tailscaled ]]; then
    install -m 644 "$src/systemd/tailscaled.defaults" /etc/default/tailscaled
fi
if [[ -f $dropin/override.conf ]] && ! cmp -s override.conf "$dropin/override.conf"; then
    cp -f "$dropin/override.conf" "$dropin/override.conf.bak"
fi
install -m 644 override.conf "$dropin/override.conf"
install -m 644 "$src/systemd/tailscaled.service" "$units/"
cat > /etc/atomic-update.conf.d/tailscale.conf <<'KEEP'
/etc/default/tailscaled
/etc/profile.d/tailscale.sh
/etc/systemd/system/tailscaled.service
/etc/systemd/system/tailscaled.service.d/override.conf
/etc/systemd/system/multi-user.target.wants/tailscaled.service
/etc/systemd/system/usr-local-bin.mount
KEEP

# Migrate old system-extension installations only after staging succeeded.
if [[ -d /var/lib/extensions/tailscale ]]; then
    systemd-sysext unmerge
    rm -rf /var/lib/extensions/tailscale
    systemd-sysext merge
fi
systemctl daemon-reload
systemctl enable tailscaled.service
systemctl start usr-local-bin.mount
[[ /usr/local/bin -ef /opt/tailscale ]] || { echo "Tailscale bind mount unavailable." >&2; exit 1; }
# Restart last. A Tailscale SSH session may disconnect here.
systemctl restart tailscaled.service
systemctl is-active --quiet tailscaled.service
echo "Installed. Existing Tailscale login and auto-update preferences are preserved."
