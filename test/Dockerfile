FROM ubuntu:24.04
ENV container=docker
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends systemd systemd-sysv dbus curl ca-certificates jq wget util-linux && \
    systemctl mask usr-local.mount && mkdir -p /usr/local/bin /etc/default && \
    echo 'FLAGS="--tun=userspace-networking"' > /etc/default/tailscaled && \
    echo 'PORT="41641"' >> /etc/default/tailscaled && \
    rm /etc/debian_version && touch /etc/arch-release
COPY tailscale.sh uninstall.sh override.conf usr-local-bin.mount /fixture/
COPY test/upstream /fixture/upstream
COPY test/native.sh /fixture/test/
CMD ["/sbin/init"]
