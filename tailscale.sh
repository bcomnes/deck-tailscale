#!/usr/bin/env bash
set -euo pipefail
umask 022

die() { echo "$*" >&2; exit 1; }
usage() { echo "Usage: sudo bash tailscale.sh [install|repair] [--keep-operator] | uninstall"; }
action=auto
configure_operator=true
case ${1:-} in
    install|repair|uninstall) action=$1; shift ;;
    --help|-h) usage; exit 0 ;;
esac
if [[ $action != uninstall && ${1:-} == --keep-operator ]]; then
    configure_operator=false
    shift
fi
[[ $# == 0 ]] || { usage >&2; exit 2; }
if [[ $action != uninstall && $(uname -sm) != "Linux x86_64" ]]; then
    die "This installer requires x86-64 Linux."
fi
[[ $EUID == 0 ]] || die "Run with sudo."
repo=$(cd -- "$(dirname -- "$0")" && pwd)
cd "$repo"
units=/etc/systemd/system
mount_unit=$units/usr-local-bin.mount
dropin=$units/tailscaled.service.d
service=$units/tailscaled.service
keep=/etc/atomic-update.conf.d/tailscale.conf
profile=/etc/profile.d/tailscale.sh
defaults=/etc/default/tailscaled

# Lock a stable directory across detection, installation and removal.
exec 9</opt
flock -n 9 || die "Another installation or removal is running."
for path in /opt /opt/tailscale "$dropin" "$mount_unit" "$service" "$dropin/override.conf" "$keep" "$profile" "$defaults"; do
    [[ ! -L $path ]] || die "Unexpected symlink at $path."
    if [[ -e $path ]]; then
        [[ $(stat -c %u "$path") == 0 && $((8#$(stat -c %a "$path") & 022)) == 0 ]] ||
            die "Unsafe owner or permissions on $path."
    fi
done

# Never shadow a packaged service or stop a different daemon after an image change.
fragment=$(systemctl show -p FragmentPath --value tailscaled.service)
[[ -z $fragment || $fragment == "$service" ]] || die "Another installation owns $fragment."
for path in /run/systemd/system /usr/local/lib/systemd/system /usr/lib/systemd/system; do
    [[ ! -e $path/tailscaled.service ]] || die "Conflicting unit: $path/tailscaled.service"
done
if [[ -e /var/lib/extensions/tailscale || -L /var/lib/extensions/tailscale ]]; then
    die "Legacy Tailscale system extension detected. Migrate it separately before using this installer."
fi

# Recognize the official /opt install and this fork, even if a binary is missing.
layout=none
owns_mount=false
if [[ -f $mount_unit ]] && grep -Fxq 'What=/opt/tailscale' "$mount_unit" &&
    grep -Fxq 'Where=/usr/local/bin' "$mount_unit"; then
    owns_mount=true
    layout=native
elif [[ -f $dropin/override.conf ]]; then
    if grep -q '^ExecStart=/opt/tailscale/tailscaled ' "$dropin/override.conf"; then
        layout=upstream
    elif grep -Fxq 'Requires=usr-local-bin.mount' "$dropin/override.conf" &&
        grep -q '^ExecStart=/usr/local/bin/tailscaled ' "$dropin/override.conf"; then
        layout=native
    fi
elif [[ -f $keep && -d /opt/tailscale ]] && grep -Fxq /etc/profile.d/tailscale.sh "$keep"; then
    layout=upstream
fi
# The image updater can preserve only part of the native installation.
# A live bind can outlast both its unit file and the service override.
bound=false
if mountpoint -q /usr/local/bin && [[ /usr/local/bin -ef /opt/tailscale ]]; then
    bound=true
fi
if [[ $layout == upstream ]] && { [[ $bound == true ]] ||
    grep -Fxqs /etc/systemd/system/usr-local-bin.mount "$keep"; }; then
    layout=native
fi
if [[ -f $service ]] && ! grep -q '^ExecStart=/usr/sbin/tailscaled ' "$service"; then
    die "Unrecognized $service. Refusing to replace or remove it."
fi
if [[ $layout == none ]]; then
    if [[ -e $service || -e $dropin/override.conf || -e /opt/tailscale/tailscaled || -e /opt/tailscale/tailscale ]]; then
        die "Unrecognized Tailscale installation. Refusing to replace or remove it."
    fi
    case "$action" in
        repair) die "No deck-tailscale installation found. Use install." ;;
        uninstall) echo "Already uninstalled."; exit 0 ;;
        *) action=install ;;
    esac
elif [[ $action != uninstall ]]; then
    action=repair
fi
echo "Action: $action (detected layout: $layout)"

if [[ $action == uninstall ]]; then
    if [[ $layout == native ]]; then
        if [[ -e $mount_unit && $owns_mount != true ]]; then die "Unrelated mount unit."; fi
        if mountpoint -q /usr/local/bin && [[ $bound != true ]]; then die "Unrelated mount at /usr/local/bin."; fi
    fi
    if [[ -f $service ]]; then
        systemctl disable --now tailscaled.service
    else
        if systemctl is-active --quiet tailscaled.service; then systemctl stop tailscaled.service; fi
        link=$units/multi-user.target.wants/tailscaled.service
        if [[ -L $link && $(readlink "$link") == "$service" ]]; then rm -f "$link"; fi
    fi
    if [[ $layout == native ]]; then
        if [[ $bound == true ]]; then
            systemctl stop usr-local-bin.mount
            [[ ! /usr/local/bin -ef /opt/tailscale ]] || die "Unable to detach the Tailscale bind mount."
        fi
        if [[ $owns_mount == true ]]; then
            rm -f "$mount_unit"
        fi
    fi
    rm -f "$service" "$keep" /opt/tailscale/{tailscale,tailscaled}
    # shellcheck disable=SC2016 # Compare the literal login script.
    if [[ -f $profile ]] && cmp -s "$profile" <(echo 'PATH="$PATH:/opt/tailscale"'); then
        rm -f "$profile"
    fi
    # Keep local configuration available for a later install.
    rm -f "$dropin/override.conf"
    rmdir /opt/tailscale "$dropin" 2>/dev/null || true
    systemctl daemon-reload
    echo "Removed Tailscale. Retained /var/lib/tailscale, $defaults and any override backup."
    exit 0
fi

for file in override.conf usr-local-bin.mount; do
    [[ -f $file ]] || die "Missing $file. Use a complete checkout."
done
# A global bind is needed because the updater starts in a separate systemd unit.
# Never hide a user's tools or take over a different mount.
[[ -d /usr/local/bin && ! -L /usr/local/bin ]] || { echo "Expected /usr/local/bin directory." >&2; exit 1; }
if [[ -e $mount_unit && $owns_mount != true ]]; then
    die "Existing $mount_unit is unrelated."
fi
if mountpoint -q /usr/local/bin; then
    # A lost mount unit can be reconstructed while its original bind is live.
    [[ $layout == native && /usr/local/bin -ef /opt/tailscale ]] || die "Unrelated mount at /usr/local/bin."
else
    if [[ ! -f $mount_unit ]] && systemctl cat usr-local-bin.mount &>/dev/null; then
        die "An existing unit manages /usr/local/bin."
    fi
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

# Only expose the two vendor binaries on the system-wide executable path.
if [[ -d /opt/tailscale && ! -f $mount_unit ]]; then
    extra=$(find /opt/tailscale -mindepth 1 -maxdepth 1 ! -name tailscale ! -name tailscaled -print -quit)
    [[ -z $extra ]] || { echo "Unexpected file in /opt/tailscale: $extra" >&2; exit 1; }
fi
mkdir -p /opt/tailscale

# Establish ownership before the first binary write so interrupted installs can retry.
install -m 644 usr-local-bin.mount "$mount_unit"

# Replace files by rename so the running daemon survives until the last step.
for binary in tailscale tailscaled; do
    install -m 755 "$src/$binary" "/opt/tailscale/.$binary.install"
    mv -fT "/opt/tailscale/.$binary.install" "/opt/tailscale/$binary"
done
mkdir -p "$dropin" /etc/{default,profile.d,atomic-update.conf.d}
if [[ ! -e /etc/profile.d/tailscale.sh ]]; then
    # shellcheck disable=SC2016 # Expand PATH at login.
    echo 'PATH="$PATH:/opt/tailscale"' > /etc/profile.d/tailscale.sh
fi
if [[ ! -e /etc/default/tailscaled ]]; then
    install -m 644 "$src/systemd/tailscaled.defaults" /etc/default/tailscaled
fi
if [[ -f $dropin/override.conf ]] && ! cmp -s override.conf "$dropin/override.conf"; then
    backup=$dropin/override.conf.bak
    if [[ -e $backup || -L $backup ]]; then backup=$(mktemp "$backup.XXXXXXXX"); fi
    cp "$dropin/override.conf" "$backup"
    echo "Saved previous override at $backup"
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

systemctl daemon-reload
systemctl enable tailscaled.service
systemctl start usr-local-bin.mount
[[ /usr/local/bin -ef /opt/tailscale ]] || { echo "Tailscale bind mount unavailable." >&2; exit 1; }
read_operator() {
    /usr/local/bin/tailscale debug prefs |
        jq -er 'if type == "object" and has("WantRunning") then .OperatorUser // "" else error("Unexpected Tailscale preferences") end'
}
# An unauthenticated daemon can hold preferences only in memory. Capture
# its operator before restart, then prefer any saved operator loaded on start.
prior_operator=''
if [[ $configure_operator == true ]] && systemctl is-active --quiet tailscaled.service; then
    prior_operator=$(read_operator)
fi
# Restart before checking the active profile. A Tailscale SSH session may disconnect here.
systemctl restart tailscaled.service
systemctl is-active --quiet tailscaled.service
pid=$(systemctl show tailscaled.service -p MainPID --value)
[[ $(readlink "/proc/$pid/exe") == /usr/local/bin/tailscaled ]] || die "Daemon started from an unexpected path."
# Set only the missing operator. Never use "up --reset" on an existing profile.
cli=/usr/local/bin/tailscale
login_flags=''
if [[ $configure_operator == true ]]; then
    operator=$(read_operator)
    if [[ -z $operator ]]; then
        if [[ -n $prior_operator ]]; then
            operator=$prior_operator
        elif id -u deck >/dev/null 2>&1; then
            operator=deck
        else
            echo "No local deck account. Leaving the operator unset." >&2
        fi
        if [[ -n $operator ]]; then
            "$cli" set --operator="$operator"
            [[ $(read_operator) == "$operator" ]] || die "Unable to verify the Tailscale operator."
        fi
    fi
    if [[ -n $operator ]]; then
        echo "Local Tailscale operator: $operator"
        if [[ $operator == deck ]]; then login_flags=' --operator=deck'; fi
    fi
fi
echo "Tailscale is running. Existing login and auto-update preferences are preserved."
if [[ $action == install ]]; then
    echo "For a new device, sign in with: sudo /usr/local/bin/tailscale up --qr$login_flags"
fi
