#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Darwin ]] || { echo 'Run on Mac Studio' >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
read -rp 'Mac Studio private LAN IP: ' STUDIO_LAN_IP
[[ "$STUDIO_LAN_IP" =~ ^[0-9a-fA-F.:]+$ ]] || exit 1
read -rp 'Dedicated standard macOS user [jupyter]: ' JUPYTER_USER
JUPYTER_USER=${JUPYTER_USER:-jupyter}
id "$JUPYTER_USER" >/dev/null || { echo 'First create the standard macOS user in System Settings.'; exit 1; }
[[ $(id -u "$JUPYTER_USER") -ge 500 ]] || { echo 'Use a normal macOS user' >&2; exit 1; }
if groups "$JUPYTER_USER" | grep -qw admin; then echo 'Refusing to run as admin user' >&2; exit 1; fi
command -v brew >/dev/null || { echo 'Install Homebrew first'; exit 1; }
PYTHON=$(brew --prefix python@3.13)/bin/python3.13
[[ -x "$PYTHON" ]] || { echo 'Run: brew install python@3.13'; exit 1; }
sudo mkdir -p /opt/colabstudio /etc/colabstudio
sudo "$PYTHON" -m venv /opt/colabstudio/venv
sudo /opt/colabstudio/venv/bin/python -m pip install --upgrade pip
sudo /opt/colabstudio/venv/bin/python -m pip install -r "$ROOT/studio/requirements.txt"
sudo chown -R root:wheel /opt/colabstudio
sudo chmod -R go-w /opt/colabstudio
if [[ ! -s /etc/colabstudio/jupyter-token ]]; then
  TOKEN=$(python3 -c 'import secrets;print(secrets.token_urlsafe(48))')
  printf '%s\n' "$TOKEN" | sudo tee /etc/colabstudio/jupyter-token >/dev/null
  sudo chmod 600 /etc/colabstudio/jupyter-token
fi
# The daemon can read the token only via root-owned launch script which drops privileges.
# Instead place the token in an access-controlled folder owned by the standard account.
HOME_DIR=$(dscl . -read "/Users/$JUPYTER_USER" NFSHomeDirectory | awk '{print $2}')
sudo install -d -o "$JUPYTER_USER" -g staff -m 700 "$HOME_DIR/.config/colabstudio"
sudo cp /etc/colabstudio/jupyter-token "$HOME_DIR/.config/colabstudio/jupyter-token"
sudo chown "$JUPYTER_USER":staff "$HOME_DIR/.config/colabstudio/jupyter-token"
sudo chmod 600 "$HOME_DIR/.config/colabstudio/jupyter-token"
sudo install -d -o "$JUPYTER_USER" -g staff -m 700 "$HOME_DIR/notebooks"
sudo install -d -o "$JUPYTER_USER" -g staff -m 700 "$HOME_DIR/datasets"
sudo install -d -o "$JUPYTER_USER" -g staff -m 700 "$HOME_DIR/outputs"
sudo mkdir -p /var/log/colabstudio
sudo chown "$JUPYTER_USER":staff /var/log/colabstudio
# Uses environment variables consumed by Jupyter; no fixed IP in the repo.
cat > /tmp/colabstudio-plist-$$ <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.colabstudio.jupyter</string>
<key>UserName</key><string>$JUPYTER_USER</string>
<key>ProgramArguments</key><array><string>/opt/colabstudio/venv/bin/jupyter</string><string>lab</string>
<string>--ServerApp.ip=$STUDIO_LAN_IP</string><string>--ServerApp.port=8888</string>
<string>--ServerApp.port_retries=0</string><string>--ServerApp.open_browser=False</string>
<string>--ServerApp.root_dir=$HOME_DIR/notebooks</string>
<string>--ServerApp.allow_origin=https://colab.research.google.com</string>
<string>--ServerApp.allow_credentials=True</string>
<string>--ServerApp.allow_remote_access=True</string>
<string>--ServerApp.trust_xheaders=False</string></array>
<key>EnvironmentVariables</key><dict><key>HOME</key><string>$HOME_DIR</string>
<key>JUPYTER_TOKEN_FILE</key><string>$HOME_DIR/.config/colabstudio/jupyter-token</string></dict>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>/var/log/colabstudio/jupyter.log</string>
<key>StandardErrorPath</key><string>/var/log/colabstudio/jupyter-error.log</string>
</dict></plist>
PLIST
sudo install -o root -g wheel -m 644 /tmp/colabstudio-plist-$$ /Library/LaunchDaemons/com.colabstudio.jupyter.plist
rm -f /tmp/colabstudio-plist-$$
sudo launchctl bootout system/com.colabstudio.jupyter 2>/dev/null || true
sudo launchctl bootstrap system /Library/LaunchDaemons/com.colabstudio.jupyter.plist
cat <<HELP
Installed. **Critical:** enable host firewall restrictions so ONLY the web server IP can reach $STUDIO_LAN_IP:8888.
macOS Application Firewall alone is not a suitable source-IP allowlist; use pf or network ACLs.
Never add an inbound router port-forward for 8888.
Token stored locally at /etc/colabstudio/jupyter-token; transfer securely to gateway host.
HELP
