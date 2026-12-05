#!/bin/sh
set -eu
STATE=/tmp/ops-install
fail() { echo "ops-install: $*" >&2; logger -t ops-install "$*"; exit 1; }

if [ "${1:-}" = --install ]; then
    [ -s "$STATE/authorized_keys" ] || fail "Missing authorized_keys"
    name=$(cat "$STATE/hostname")
    mkdir -p /target/home/user1/.ssh
    cp "$STATE/authorized_keys" /target/home/user1/.ssh/authorized_keys
    in-target ssh-keygen -l -f /home/user1/.ssh/authorized_keys >/dev/null || fail "Invalid public keys"
    in-target chown -R user1:user1 /home/user1/.ssh
    chmod 700 /target/home/user1/.ssh
    chmod 600 /target/home/user1/.ssh/authorized_keys
    mkdir -p /target/etc/ssh/sshd_config.d /target/etc/sudoers.d
    printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no' > /target/etc/ssh/sshd_config.d/00-ops-install.conf
    printf '%s\n' 'user1 ALL=(ALL:ALL) NOPASSWD: ALL' > /target/etc/sudoers.d/90-ops-user1
    chmod 440 /target/etc/sudoers.d/90-ops-user1
    in-target visudo -c
    printf '%s\n' "$name" > /target/etc/hostname
    sed -i '/^127\.0\.1\.1[[:space:]]/d' /target/etc/hosts
    printf '127.0.1.1\t%s.local %s\n' "$name" "$name" >> /target/etc/hosts
    exit 0
fi

url=${1:-}
case "$url" in https://*\?*) ;; *) fail "Expected HTTPS preseed URL with query";; esac
base=${url%%\?*}
query=${url#*\?}
name=debian-server
keys=
seen_name=0
seen_keys=0
while [ -n "$query" ]; do
    item=${query%%&*}
    case "$query" in *\&*) query=${query#*&};; *) query=;; esac
    case "$item" in
        hostname=*) [ "$seen_name" = 0 ] || fail "Duplicate hostname"; seen_name=1; name=${item#*=};;
        authorized_keys=*) [ "$seen_keys" = 0 ] || fail "Duplicate authorized_keys"; seen_keys=1; keys=${item#*=};;
        *) fail "Unknown parameter";;
    esac
done
case "$name" in ''|-*|*-|*[!a-zA-Z0-9-]*) fail "Invalid hostname";; esac
[ "${#name}" -le 63 ] || fail "Hostname too long"
[ -n "$keys" ] || fail "authorized_keys required"
case "$keys" in
    *%*|*\#*|*\?*|*[[:space:]]*) fail "Unsupported key URL characters";;
    https://*) key_url=$keys;;
    *://*|/*) fail "Use HTTPS or a relative path";;
    *) key_url="${base%/*}/$keys";;
esac
umask 077
mkdir -p "$STATE"
preseed_fetch "$key_url" "$STATE/authorized_keys" || fail "Key download failed"
# Installer environment may not have ssh-keygen; check plain public-key shape now.
awk 'NF && $1 !~ /^#/ { if ($1 !~ /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com)$/ || $2 !~ /^[A-Za-z0-9+\/=]+$/) exit 1; n++ } END { if (!n) exit 1 }' "$STATE/authorized_keys" || fail "Expected plain SSH public keys"
printf '%s\n' "$name" > "$STATE/hostname"
debconf-set netcfg/get_hostname "$name"
debconf-set netcfg/hostname "$name"
