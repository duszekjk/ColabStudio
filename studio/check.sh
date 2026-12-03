#!/usr/bin/env bash
set -euo pipefail
sudo launchctl print system/com.colabstudio.jupyter | head -40
/opt/colabstudio/venv/bin/python - <<'PY'
import sys, importlib.metadata as m
print('Python', sys.version)
for name in ['jupyterlab','notebook','numpy','scipy','pandas']:
    print(name, m.version(name))
PY
