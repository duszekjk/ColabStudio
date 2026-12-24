#!/bin/bash
set -euo pipefail
[[ "$(uname)" == Darwin && "$(id -u)" != 0 ]] || { echo "Run on macOS as your normal user (no sudo)" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENV="$ROOT/.venv"
[[ -x "$VENV/bin/jupyter" ]] || { echo "First install Jupyter in $VENV" >&2; exit 1; }
command -v swiftc >/dev/null || { echo "Install Xcode Command Line Tools" >&2; exit 1; }
# Stop only our managed runtime before checking the port; never kill unrelated processes.
launchctl bootout "gui/$(id -u)/com.colabstudio.local" 2>/dev/null || true
if /usr/sbin/lsof -nP -iTCP:8888 -sTCP:LISTEN | grep -q LISTEN; then
  echo "Port 8888 is in use by another process. Stop it before installing." >&2
  /usr/sbin/lsof -nP -iTCP:8888 -sTCP:LISTEN >&2
  exit 1
fi
# On modern macOS the sealed system volume is read-only. /etc/synthetic.conf
# declares a root-level symlink, materialized by macOS at the next boot.
# Keep the real compatibility tree in the user's writable home directory.
COLAB_CONTENT="$HOME/.config/colabstudio/content"
mkdir -p "$COLAB_CONTENT/gdrive/MyDrive"
if [[ ! -e /content && ! -L /content ]]; then
  echo "macOS must create /content via /etc/synthetic.conf at boot."
  echo "One-time administrator authorization is required; a reboot follows installation."
  if /usr/bin/grep -Eq '^[[:space:]]*content([[:space:]]|$)' /etc/synthetic.conf 2>/dev/null; then
    echo "/etc/synthetic.conf already defines content, but /content is unavailable. Reboot or inspect that entry." >&2
    exit 1
  fi
  # synthetic.conf expects a target without a leading slash.
  SYNTH_TARGET="${COLAB_CONTENT#/}"
  /usr/bin/printf 'content\t%s\n' "$SYNTH_TARGET" | sudo /usr/bin/tee -a /etc/synthetic.conf >/dev/null
  echo "Configured /content -> $COLAB_CONTENT. Reboot macOS, then rerun this installer."
  exit 0
fi
if [[ ! -d /content || ! -w /content ]]; then
  echo "/content is not a writable directory for this user; refusing to alter it." >&2
  exit 1
fi
if [[ ! -d /content/gdrive/MyDrive || ! -w /content/gdrive/MyDrive ]]; then
  echo "/content/gdrive/MyDrive is not writable. Verify /content points to $COLAB_CONTENT." >&2
  exit 1
fi
mkdir -p "$HOME/.config/colabstudio" "$HOME/Notebooks" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/ColabStudio" "$HOME/Applications"
if [[ ! -s "$HOME/.config/colabstudio/jupyter-token" ]]; then
  /usr/bin/openssl rand -hex 32 > "$HOME/.config/colabstudio/jupyter-token"
fi
chmod 700 "$HOME/.config/colabstudio"
chmod 600 "$HOME/.config/colabstudio/jupyter-token"
# Provision Colab's essential ML stack on first installation. Existing
# environments are not silently upgraded on every menu bar reinstall.
if ! "$VENV/bin/python" -c 'import tensorflow, keras; from tensorflow.keras.optimizers import get' >/dev/null 2>&1; then
  echo "ColabStudio TensorFlow/Keras baseline is missing; installing scientific packages."
  bash "$ROOT/studio/local/install-colab-packages.sh"
fi
# Install the compatibility module directly into Jupyter's virtual environment.
SITE_PACKAGES="$("$VENV/bin/python" -c 'import sysconfig; print(sysconfig.get_path("purelib"))')"
mkdir -p "$SITE_PACKAGES/google/colab"
install -m 644 "$ROOT/studio/local/compat/google/colab/__init__.py" "$SITE_PACKAGES/google/colab/__init__.py"
install -m 644 "$ROOT/studio/local/compat/google/colab/drive.py" "$SITE_PACKAGES/google/colab/drive.py"
rm -f "$SITE_PACKAGES/colabstudio-compat.pth"
"$VENV/bin/python" -c 'from google.colab import drive; print("ColabStudio compatibility module:", drive.__file__)'
install -m 600 "$ROOT/studio/local/jupyter_server_config.py" "$HOME/.config/colabstudio/jupyter_server_config.py"
install -m 700 "$ROOT/studio/local/open-notebook.py" "$HOME/.config/colabstudio/open-notebook.py"
APP="$HOME/Applications/ColabStudio.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Use the Google Colab brand icon. Cache it so subsequent installs work offline.
ICON="$HOME/.config/colabstudio/google-colab.png"
if [[ ! -s "$ICON" ]]; then
  if /usr/bin/curl --fail --location --silent --retry 2 \
    'https://colab.research.google.com/img/colab_favicon_256px.png' \
    --output "$ICON.tmp" && /usr/bin/sips -g format "$ICON.tmp" | /usr/bin/grep -q 'format: png'; then
    mv "$ICON.tmp" "$ICON"
  else
    echo "Warning: Colab icon unavailable; installing with the fallback icon." >&2
    rm -f "$ICON.tmp"
  fi
fi
if [[ -s "$ICON" ]]; then
  cp "$ICON" "$APP/Contents/Resources/Colab.png"
  ICONSET="$(mktemp -d)/Colab.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    /usr/bin/sips -s format png -z "$size" "$size" "$ICON" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    /usr/bin/sips -s format png -z "$((size * 2))" "$((size * 2))" "$ICON" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  /usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Colab.icns"
  rm -rf "${ICONSET%/*}"
fi
swiftc -parse-as-library -O "$ROOT/studio/menubar/main.swift" -o "$APP/Contents/MacOS/ColabStudio"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ColabStudio</string>
<key>CFBundleIdentifier</key><string>com.colabstudio.menubar</string>
<key>CFBundleName</key><string>ColabStudio</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Jupyter Notebook</string>
<key>CFBundleTypeExtensions</key><array><string>ipynb</string></array>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Alternate</string>
</dict></array>
<key>CFBundleIconFile</key><string>Colab</string>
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
<key>EnvironmentVariables</key><dict>
<key>COLABSTUDIO_MODE_FILE</key><string>$HOME/.config/colabstudio/runtime-mode</string>
</dict>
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
/usr/bin/touch "$APP"
if [[ -x /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister ]]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
fi
echo "Installed local Jupyter and menu bar app. Both start at user login."
