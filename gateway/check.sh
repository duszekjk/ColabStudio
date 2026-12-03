#!/usr/bin/env bash
set -euo pipefail
systemctl is-active --quiet colabstudio-gateway && echo 'Gateway process active'
curl -fsSI http://127.0.0.1:8765/lab | grep -Eq '^HTTP/[0-9.]+ 303|^HTTP/[0-9.]+ 403'
echo 'Unauthenticated HTTP denied or redirected'
ss -ltn | grep ':8765' || true
