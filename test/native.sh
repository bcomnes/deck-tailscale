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
reject_all() {
    local mode
    for mode in install repair uninstall; do
        if bash /fixture/tailscale.sh "$mode"; then exit 1; fi
    done
}
mkdir -p /fixture/mock-bin
printf '#!/bin/sh\necho Linux aarch64\n' > /fixture/mock-bin/uname
chmod +x /fixture/mock-bin/uname
if PATH=/fixture/mock-bin:$PATH bash /fixture/tailscale.sh install; then exit 1; fi
[[ ! -e /opt/tailscale ]]
mkdir -p /var/lib/extensions/tailscale
touch /var/lib/extensions/tailscale/keep-me
reject_all
rm /var/lib/extensions/tailscale/keep-me
rmdir /var/lib/extensions/tailscale
printf '[Service]\nExecStart=/bin/sleep infinity\n' > /run/systemd/system/tailscaled.service
systemctl daemon-reload
systemctl start tailscaled
reject_all
systemctl is-active --quiet tailscaled
systemctl stop tailscaled
rm /run/systemd/system/tailscaled.service
systemctl daemon-reload
touch /usr/local/bin/.existing
if bash /fixture/tailscale.sh; then exit 1; fi
test -f /usr/local/bin/.existing
rm /usr/local/bin/.existing

useradd deck
useradd otheroperator
check_operator() {
    /opt/tailscale/tailscale debug prefs | jq -e --arg expected "$1" '(.OperatorUser // "") == $expected' >/dev/null
}

# Model a read-only image with an empty local bin directory.
mount --bind /usr /usr
mount -o remount,bind,ro /usr
bash /fixture/tailscale.sh install
check_operator deck
runuser -u deck -- /usr/local/bin/tailscale set --update-check=true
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
# A later image may supply its own binary. Even failed startup cleanup must
# never execute it when the mount condition skips our bind.
mount -t tmpfs tmpfs /usr/local/bin
printf '#!/bin/sh\ntouch /tmp/wrong-cleanup\n' > /usr/local/bin/tailscaled
chmod +x /usr/local/bin/tailscaled
if systemctl start tailscaled; then exit 1; fi
systemctl stop tailscaled
[[ ! -e /tmp/wrong-cleanup ]]
umount /usr/local/bin
systemctl reset-failed
systemctl start tailscaled
check_paths
/usr/local/bin/tailscale set --operator=
bash /fixture/tailscale.sh repair --keep-operator
check_paths
check_operator ""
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
check_operator ""
bash /fixture/tailscale.sh repair
check_paths
check_operator deck
grep -Fx 'existing backup' "$dropin/override.conf.bak"
cmp /etc/default/tailscaled /tmp/defaults
test -e /var/lib/tailscale/keep-me
# A signed-out daemon may only hold the operator in memory.
/opt/tailscale/tailscale set --operator=otheroperator
check_operator otheroperator
bash /fixture/tailscale.sh repair
check_operator otheroperator
# Missing files after a partial image migration should be recoverable.
systemctl stop tailscaled
rm /opt/tailscale/tailscale /etc/atomic-update.conf.d/tailscale.conf /etc/systemd/system/usr-local-bin.mount
bash /fixture/tailscale.sh repair
check_paths
grep -Fx /etc/systemd/system/usr-local-bin.mount /etc/atomic-update.conf.d/tailscale.conf
# Only the keep list and active bind survive this simulated partial migration.
rm /etc/systemd/system/usr-local-bin.mount "$dropin/override.conf"
systemctl daemon-reload
mountpoint -q /usr/local/bin
bash /fixture/tailscale.sh uninstall
if mountpoint -q /usr/local/bin; then exit 1; fi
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
