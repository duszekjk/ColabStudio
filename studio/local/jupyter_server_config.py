from pathlib import Path
from traitlets.config import get_config

c = get_config()
token = (Path.home() / ".config/colabstudio/jupyter-token").read_text().strip()
if not token:
    raise RuntimeError("Empty ColabStudio token")
c.IdentityProvider.token = token
c.ServerApp.ip = "127.0.0.1"
c.ServerApp.port = 8888
c.ServerApp.port_retries = 0
c.ServerApp.open_browser = False
c.ServerApp.allow_origin = "https://colab.research.google.com"
c.ServerApp.allow_credentials = True
c.ServerApp.root_dir = str(Path.home() / "Notebooks")
