#!/usr/bin/env bash
set -euxo pipefail
[[ -f /.dockerenv && -f /fixture/test/native.sh ]] || exit 1
trap 'journalctl -u usr-local-bin.mount -u tailscaled --no-pager -n 40' ERR
for _ in {1..100}; do
    [[ -S /run/systemd/private ]] && break
    sleep 0.1
done
systemctl is-system-running --wait || systemctl is-system-running | grep -Fx degraded
# Use a runtime-only override so the fresh install must create its own defaults.
mkdir -p /run/systemd/system/tailscaled.service.d
echo 'FLAGS="--tun=userspace-networking"' > /run/test-flags
printf '[Service]\nEnvironmentFile=/run/test-flags\n' > /run/systemd/system/tailscaled.service.d/test.conf
test ! -e /etc/default/tailscaled
if bash /fixture/tailscale.sh repair; then exit 1; fi
bash /fixture/tailscale.sh uninstall
touch /usr/local/bin/.existing
if bash /fixture/tailscale.sh; then exit 1; fi
test -f /usr/local/bin/.existing
rm /usr/local/bin/.existing

# Model a read-only image with an empty local bin directory.
mount --bind /usr /usr
mount -o remount,bind,ro /usr
bash /fixture/tailscale.sh install
check_paths() {
    systemctl is-active --quiet tailscaled
    local pid
    pid=$(systemctl show tailscaled -p MainPID --value)
    [[ $(readlink "/proc/$pid/exe") == /usr/local/bin/tailscaled ]]
    [[ /usr/local/bin/tailscale -ef /opt/tailscale/tailscale ]]
    [[ /usr/local/bin/tailscaled -ef /opt/tailscale/tailscaled ]]
    systemd-run --wait --pipe --collect /usr/local/bin/tailscale version --json
}
check_paths
grep -F 'PORT=' /etc/default/tailscaled
grep -Fx /etc/systemd/system/usr-local-bin.mount /etc/atomic-update.conf.d/tailscale.conf
systemd-analyze verify tailscaled.service usr-local-bin.mount
# Exercise the real Tailscale updater with a previous stable binary, without
# enrolling a device. Use the command the daemon launches for remote updates.
stable=$(/usr/local/bin/tailscale version | head -1)
curl -fsSL https://pkgs.tailscale.com/stable/tailscale_1.104.7_amd64.tgz -o /tmp/old.tgz
digest=$(curl -fsSL https://pkgs.tailscale.com/stable/tailscale_1.104.7_amd64.tgz.sha256)
echo "$digest  /tmp/old.tgz" | sha256sum -c -
systemctl stop tailscaled
tar xzf /tmp/old.tgz -C /tmp
cp /tmp/tailscale_1.104.7_amd64/{tailscale,tailscaled} /opt/tailscale/
systemctl start tailscaled
check_paths
systemd-run --wait --pipe --collect /usr/local/bin/tailscale update --yes
check_paths
[[ $(/opt/tailscale/tailscale version | head -1) == "$stable" ]]
[[ $(/opt/tailscale/tailscaled --version | head -1) == "$stable" ]]
systemctl stop tailscaled usr-local-bin.mount
systemctl start tailscaled
check_paths
bash /fixture/tailscale.sh
check_paths
bash /fixture/uninstall.sh
! mountpoint -q /usr/local/bin || exit 1
[[ ! -e /etc/systemd/system/usr-local-bin.mount && ! -e /opt/tailscale/tailscaled ]]

# Run the pinned official installer unmodified, then adopt it in place.
mkdir -p /etc/atomic-update.conf.d /etc/profile.d
echo '# local settings' >> /etc/default/tailscaled
(cd /fixture/upstream && bash tailscale.sh)
pid=$(systemctl show tailscaled.service -p MainPID --value)
[[ $(readlink "/proc/$pid/exe") == /opt/tailscale/tailscaled ]]
mkdir -p /var/lib/tailscale
touch /var/lib/tailscale/keep-me
cp /etc/default/tailscaled /tmp/defaults
dropin=/etc/systemd/system/tailscaled.service.d
echo "existing backup" > "$dropin/override.conf.bak"
bash /fixture/tailscale.sh repair
check_paths
grep -Fx 'existing backup' "$dropin/override.conf.bak"
cmp /etc/default/tailscaled /tmp/defaults
test -e /var/lib/tailscale/keep-me
# Missing files after a partial image migration should be recoverable.
systemctl stop tailscaled
rm /opt/tailscale/tailscale /etc/atomic-update.conf.d/tailscale.conf /etc/systemd/system/usr-local-bin.mount
bash /fixture/tailscale.sh repair
check_paths
grep -Fx /etc/systemd/system/usr-local-bin.mount /etc/atomic-update.conf.d/tailscale.conf
bash /fixture/tailscale.sh uninstall
bash /fixture/tailscale.sh uninstall
test -e /var/lib/tailscale/keep-me
cmp /etc/default/tailscaled /tmp/defaults
[[ ! -e $dropin/override.conf && ! -e /opt/tailscale/tailscale ]]
[[ ! -e /etc/systemd/system/tailscaled.service && ! -e /etc/systemd/system/usr-local-bin.mount ]]
[[ ! -e /etc/profile.d/tailscale.sh && ! -e /etc/atomic-update.conf.d/tailscale.conf ]]
# Direct upstream removal must leave unrelated mounts and tools alone.
(cd /fixture/upstream && bash tailscale.sh)
bash /fixture/uninstall.sh
[[ ! -e /opt/tailscale/tailscaled && ! -e $dropin/override.conf ]]

# Unrelated units must survive all modes.
echo unrelated > /etc/systemd/system/tailscaled.service
for mode in install repair uninstall; do
    if bash /fixture/tailscale.sh "$mode"; then exit 1; fi
    grep -Fx unrelated /etc/systemd/system/tailscaled.service
done
