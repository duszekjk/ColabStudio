#!/bin/bash
set -euo pipefail
[[ "$(uname)" == Darwin && "$(id -u)" != 0 ]] || { echo "Run on macOS as your normal user (no sudo)" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENV="$ROOT/.venv"
[[ -x "$VENV/bin/jupyter" ]] || { echo "First install Jupyter in $VENV" >&2; exit 1; }
command -v swiftc >/dev/null || { echo "Install Xcode Command Line Tools" >&2; exit 1; }
if /usr/sbin/lsof -nP -iTCP:8888 -sTCP:LISTEN | grep -q LISTEN; then
  echo "Stop the existing manually launched Jupyter (Ctrl-C), then retry." >&2; exit 1
fi
mkdir -p "$HOME/.config/colabstudio" "$HOME/Notebooks" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/ColabStudio" "$HOME/Applications"
if [[ ! -s "$HOME/.config/colabstudio/jupyter-token" ]]; then
  /usr/bin/openssl rand -hex 32 > "$HOME/.config/colabstudio/jupyter-token"
fi
chmod 700 "$HOME/.config/colabstudio"
chmod 600 "$HOME/.config/colabstudio/jupyter-token"
install -m 600 "$ROOT/studio/local/jupyter_server_config.py" "$HOME/.config/colabstudio/jupyter_server_config.py"
APP="$HOME/Applications/ColabStudio.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -parse-as-library -O "$ROOT/studio/menubar/main.swift" -o "$APP/Contents/MacOS/ColabStudio"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ColabStudio</string>
<key>CFBundleIdentifier</key><string>com.colabstudio.menubar</string>
<key>CFBundleName</key><string>ColabStudio</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
cat > "$HOME/Library/LaunchAgents/com.colabstudio.local.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.colabstudio.local</string>
<key>ProgramArguments</key><array>
<string>$VENV/bin/jupyter</string><string>lab</string>
<string>--config=$HOME/.config/colabstudio/jupyter_server_config.py</string>
</array>
<key>WorkingDirectory</key><string>$HOME/Notebooks</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><false/>
<key>StandardOutPath</key><string>$HOME/Library/Logs/ColabStudio/jupyter.log</string>
<key>StandardErrorPath</key><string>$HOME/Library/Logs/ColabStudio/jupyter-error.log</string>
</dict></plist>
PLIST
cat > "$HOME/Library/LaunchAgents/com.colabstudio.menubar.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.colabstudio.menubar</string>
<key>ProgramArguments</key><array><string>$APP/Contents/MacOS/ColabStudio</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><false/>
<key>StandardErrorPath</key><string>$HOME/Library/Logs/ColabStudio/menubar-error.log</string>
</dict></plist>
PLIST
launchctl bootout "gui/$(id -u)/com.colabstudio.local" 2>/dev/null || true
launchctl bootout "gui/$(id -u)/com.colabstudio.menubar" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.colabstudio.local.plist"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.colabstudio.menubar.plist"
echo "Installed local Jupyter and menu bar app. Both start at user login."
