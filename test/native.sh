#!/usr/bin/env bash
set -euxo pipefail
[[ -f /.dockerenv && -f /fixture/test/native.sh ]] || exit 1
trap 'journalctl -u usr-local-bin.mount -u tailscaled --no-pager -n 40' ERR
for _ in {1..100}; do
    [[ -S /run/systemd/private ]] && break
    sleep 0.1
done
systemctl is-system-running --wait || systemctl is-system-running | grep -Fx degraded
touch /usr/local/bin/.existing
if bash /fixture/tailscale.sh; then exit 1; fi
test -f /usr/local/bin/.existing
rm /usr/local/bin/.existing

# Model a read-only image with an empty local bin directory.
mount --bind /usr/local /usr/local
mount -o remount,bind,ro /usr/local
bash /fixture/tailscale.sh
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
grep -F 'userspace-networking' /etc/default/tailscaled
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
