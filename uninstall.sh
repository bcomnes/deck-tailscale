#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 ]] || { echo "Run with sudo." >&2; exit 1; }
[[ ! -L /opt/tailscale && -d /opt/tailscale ]] || { echo "No /opt/tailscale installation." >&2; exit 1; }
exec 9</opt/tailscale
flock -n 9 || { echo "An installation or update is in progress." >&2; exit 1; }
units=/etc/systemd/system
mount_unit=$units/usr-local-bin.mount
if [[ -e $mount_unit ]]; then
    grep -Fxq 'What=/opt/tailscale' "$mount_unit" || { echo "Unrelated mount unit." >&2; exit 1; }
    if mountpoint -q /usr/local/bin && [[ ! /usr/local/bin -ef /opt/tailscale ]]; then
        echo "Unrelated /usr/local/bin mount." >&2
        exit 1
    fi
fi
if [[ -f $units/tailscaled.service ]]; then
    systemctl disable --now tailscaled.service
fi
if [[ -f $mount_unit ]]; then
    systemctl stop usr-local-bin.mount
    rm -f "$mount_unit"
fi
rm -f "$units"/tailscaled.service \
    "$units"/tailscaled.service.d/override.conf /etc/default/tailscaled \
    /etc/profile.d/tailscale.sh /etc/atomic-update.conf.d/tailscale.conf \
    /opt/tailscale/{tailscale,tailscaled}
rmdir /opt/tailscale "$units/tailscaled.service.d" 2>/dev/null || true
systemctl daemon-reload
echo "Removed Tailscale. Retained /var/lib/tailscale and any override backup."
