#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Darwin ]] || { echo 'Run on your personal macOS client'; exit 1; }
read -rp 'Public SSH hostname of your web server: ' SSH_HOST
read -rp 'Path to private SSH key [~/.ssh/id_ed25519]: ' SSH_KEY
SSH_KEY=${SSH_KEY:-$HOME/.ssh/id_ed25519}
SSH_KEY=${SSH_KEY/#\~/$HOME}
[[ -f "$SSH_KEY" ]] || { echo 'SSH private key missing' >&2; exit 1; }
read -rp 'Local forwarding port [8888]: ' LOCAL_PORT
LOCAL_PORT=${LOCAL_PORT:-8888}
[[ "$LOCAL_PORT" =~ ^[0-9]+$ ]] || exit 1
# The server-side SSH policy enforces that the destination matches the configured Mac Studio.
read -rp 'Mac Studio LAN IP (matches SSH gateway PermitOpen): ' STUDIO_LAN_IP
[[ "$STUDIO_LAN_IP" =~ ^[0-9a-fA-F.:]+$ ]] || exit 1
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/ColabStudio"
PLIST="$HOME/Library/LaunchAgents/com.colabstudio.tunnel.plist"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.colabstudio.tunnel</string>
<key>ProgramArguments</key><array>
<string>/usr/bin/ssh</string><string>-N</string>
<string>-i</string><string>$SSH_KEY</string>
<string>-o</string><string>BatchMode=yes</string>
<string>-o</string><string>ExitOnForwardFailure=yes</string>
<string>-o</string><string>ServerAliveInterval=30</string>
<string>-o</string><string>ServerAliveCountMax=3</string>
<string>-L</string><string>127.0.0.1:$LOCAL_PORT:$STUDIO_LAN_IP:8888</string>
<string>colab-tunnel@$SSH_HOST</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>15</integer>
<key>StandardErrorPath</key><string>$HOME/Library/Logs/ColabStudio/tunnel.log</string>
</dict></plist>
PLIST
chmod 600 "$PLIST"
launchctl bootout "gui/$(id -u)/com.colabstudio.tunnel" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Colab local-runtime address: http://127.0.0.1:$LOCAL_PORT/?token=<JUPYTER_TOKEN>"
echo 'The SSH host key must be verified interactively once before BatchMode can reconnect unattended.'
