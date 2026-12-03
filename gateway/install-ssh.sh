#!/usr/bin/env bash
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run with sudo on web server' >&2; exit 1; }
read -rp 'Mac Studio private LAN IP (must match gateway): ' STUDIO_LAN_IP
[[ "$STUDIO_LAN_IP" =~ ^[0-9a-fA-F.:]+$ ]] || exit 1
id colab-tunnel &>/dev/null || useradd -m -s /usr/sbin/nologin colab-tunnel
install -d -o colab-tunnel -g colab-tunnel -m 700 /home/colab-tunnel/.ssh
[[ -e /home/colab-tunnel/.ssh/authorized_keys ]] || install -o colab-tunnel -g colab-tunnel -m 600 /dev/null /home/colab-tunnel/.ssh/authorized_keys
cat <<HELP
Paste a client SSH public key on the next prompt. Never paste the private key.
HELP
read -rp 'Public key (ssh-ed25519 ...): ' SSH_KEY
[[ "$SSH_KEY" == ssh-ed25519\ * ]] || { echo 'Only Ed25519 public keys accepted' >&2; exit 1; }
printf 'restrict,port-forwarding,permitopen="%s:8888" %s\n' "$STUDIO_LAN_IP" "$SSH_KEY" >> /home/colab-tunnel/.ssh/authorized_keys
chown colab-tunnel:colab-tunnel /home/colab-tunnel/.ssh/authorized_keys
cat >/etc/ssh/sshd_config.d/90-colabstudio.conf <<CONFIG
Match User colab-tunnel
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding local
    PermitOpen $STUDIO_LAN_IP:8888
    PermitTTY no
    X11Forwarding no
    AllowAgentForwarding no
    PermitTunnel no
    ForceCommand /bin/false
CONFIG
sshd -t && (systemctl reload ssh || systemctl reload sshd)
echo 'Restricted key and sshd policy installed. Validate forbidden forwarding + no shell access.'
