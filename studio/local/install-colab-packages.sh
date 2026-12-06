#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PY="$ROOT/.venv/bin/python"
[[ -x "$PY" ]] || { echo "Missing ColabStudio virtual environment: $PY" >&2; exit 1; }
[[ "$(uname -s)" == "Darwin" && "$(uname -m)" == "arm64" ]] || { echo "This profile targets macOS Apple Silicon." >&2; exit 1; }
"$PY" - <<'PY'
import sys
if sys.version_info[:2] != (3, 13):
    raise SystemExit("ColabStudio Colab 2026.10 profile requires Python 3.13.")
PY
echo "Installing Colab 2026.10-aligned TensorFlow/Keras and useful scientific packages."
"$PY" -m pip install \
  "tensorflow==2.21.0" "keras>=3,<4" "tensorboard>=2.21,<2.22" \
  "numpy>=2.1.3,<2.4" \
  matplotlib scipy pandas scikit-learn scikit-image seaborn plotly \
  pillow opencv-python h5py tables openpyxl xlsxwriter \
  statsmodels sympy numba \
  torch torchvision torchaudio \
  transformers datasets accelerate safetensors sentence-transformers \
  albumentations optuna catboost xgboost lightgbm \
  nltk spacy tqdm ipywidgets \
  jupyterlab notebook ipykernel
"$PY" -m pip check
"$PY" - <<'PY'
import importlib
for name in ("tensorflow", "keras", "numpy", "scipy", "matplotlib", "pandas", "sklearn", "torch", "cv2", "transformers"):
    mod = importlib.import_module(name)
    print(f"{name}: {getattr(mod, '__version__', 'import OK')}")
import tensorflow as tf
from tensorflow.keras.optimizers import get
print("TensorFlow GPUs:", tf.config.list_physical_devices("GPU"))
PY
echo "Core environment installed and imports verified."
echo "Metal plugin is optional and not automatically installed: check its compatibility with TensorFlow 2.21 first."
