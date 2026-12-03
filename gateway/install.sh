#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Linux ]] || { echo 'Run on Linux web server' >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
[[ -f "$ROOT/gateway/manage.py" ]] || exit 1
read -rp 'Mac Studio private LAN IP: ' STUDIO_LAN_IP
read -rp 'Public Jupyter hostname [jupyter.duszekjk.com]: ' COLAB_DOMAIN
COLAB_DOMAIN=${COLAB_DOMAIN:-jupyter.duszekjk.com}
[[ "$STUDIO_LAN_IP" =~ ^[0-9a-fA-F.:]+$ ]] || { echo 'Enter a private LAN IP address, not a hostname'; exit 1; }
[[ "$COLAB_DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]] || exit 1
command -v python3 >/dev/null
sudo useradd --system --home /var/lib/colabstudio-gateway --shell /usr/sbin/nologin colabstudio 2>/dev/null || true
sudo install -d -o colabstudio -g colabstudio -m 700 /var/lib/colabstudio-gateway
sudo install -d -o root -g colabstudio -m 750 /etc/colabstudio-gateway
sudo python3 -m venv /opt/colabstudio-gateway/venv
sudo /opt/colabstudio-gateway/venv/bin/pip install -r "$ROOT/gateway/requirements.txt"
if ! sudo test -e /etc/colabstudio-gateway/gateway.env; then
  SECRET=$(python3 -c 'import secrets; print(secrets.token_urlsafe(64))')
  sudo tee /etc/colabstudio-gateway/gateway.env >/dev/null <<ENV
DJANGO_SECRET_KEY=$SECRET
COLAB_DOMAIN=$COLAB_DOMAIN
STUDIO_LAN_IP=$STUDIO_LAN_IP
COLAB_DB_PATH=/var/lib/colabstudio-gateway/db.sqlite3
JUPYTER_TOKEN_FILE=/etc/colabstudio-gateway/jupyter-token
ENV
fi
sudo chown root:colabstudio /etc/colabstudio-gateway/gateway.env
sudo chmod 640 /etc/colabstudio-gateway/gateway.env
if ! sudo test -e /etc/colabstudio-gateway/jupyter-token; then
  sudo install -o root -g colabstudio -m 640 /dev/null /etc/colabstudio-gateway/jupyter-token
fi
sudo chmod o+rx "$(dirname "$ROOT")" "$ROOT" "$ROOT/gateway" "$ROOT/gateway/authsite" "$ROOT/gateway/templates" 2>/dev/null || true
# Supply environment explicitly for migration.
sudo -u colabstudio env $(sudo grep -v '^#' /etc/colabstudio-gateway/gateway.env | xargs) \
 /opt/colabstudio-gateway/venv/bin/python "$ROOT/gateway/manage.py" migrate --noinput
sed "s|__CHECKOUT__|$ROOT|g" "$ROOT/gateway/colabstudio-gateway.service.template" | sudo tee /etc/systemd/system/colabstudio-gateway.service >/dev/null
sed "s|__DOMAIN__|$COLAB_DOMAIN|g" "$ROOT/gateway/apache-vhost.conf.template" | sudo tee /etc/colabstudio-gateway/apache-vhost.fragment.conf >/dev/null
sudo systemctl daemon-reload
sudo systemctl enable colabstudio-gateway
printf '\nInstalled. Before starting: transfer Jupyter token into /etc/colabstudio-gateway/jupyter-token.\n'
printf 'Then sudo systemctl restart colabstudio-gateway; configure Apache/TLS and the SSH forwarding account.\n'
printf 'Create authorized staff user in a root terminal:\n  set -a; source /etc/colabstudio-gateway/gateway.env; set +a; sudo -E -u colabstudio /opt/colabstudio-gateway/venv/bin/python %s/gateway/manage.py createsuperuser\n' "$ROOT"
