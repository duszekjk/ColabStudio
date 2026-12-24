#!/usr/bin/env python3
"""Open a Finder-selected notebook in the existing local JupyterLab runtime.

The JupyterLab server is rooted in ~/Notebooks. A link inside a dedicated
subfolder makes an external notebook visible without copying or moving it.
"""
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

HOME = pathlib.Path.home()
ROOT = HOME / "Notebooks"
LINKS = ROOT / "ColabStudio-Opened"
TOKEN_FILE = HOME / ".config/colabstudio/jupyter-token"
SERVICE = "com.colabstudio.local"
BASE = "http://127.0.0.1:8888"


def wait_for_server(token):
    ping = BASE + "/api/status?" + urllib.parse.urlencode({"token": token})
    for _ in range(60):
        try:
            with urllib.request.urlopen(ping, timeout=1) as response:
                if response.status == 200:
                    return
        except (OSError, urllib.error.URLError):
            pass
        time.sleep(0.25)
    raise RuntimeError("The local Jupyter server did not start or cannot be reached.")


def open_notebook(source):
    source = pathlib.Path(source).expanduser().resolve(strict=True)
    if not source.is_file() or source.suffix.lower() != ".ipynb":
        raise ValueError("Select an existing .ipynb notebook.")
    token = TOKEN_FILE.read_text(encoding="utf-8").strip()
    if not token:
        raise RuntimeError("ColabStudio Jupyter token is empty.")

    ROOT.mkdir(parents=True, exist_ok=True)
    try:
        relative = source.relative_to(ROOT.resolve())
    except ValueError:
        # JupyterLab requires its root to contain notebook paths; it may
        # refuse symlinks to external files depending on ContentsManager.
        # Link the parent directory so relative references still work.
        LINKS.mkdir(parents=True, exist_ok=True)
        for link in LINKS.iterdir():
            if link.is_symlink() and link.resolve() == source.parent:
                break
        else:
            link = LINKS / (source.parent.name + "-" + uuid.uuid4().hex[:12])
            link.symlink_to(source.parent, target_is_directory=True)
        relative = pathlib.Path("ColabStudio-Opened") / link.name / source.name

    command = f"gui/{subprocess.check_output(['/usr/bin/id', '-u'], text=True).strip()}/{SERVICE}"
    # Starting an already running job is unnecessary, so only kickstart if the
    # status endpoint does not respond.
    try:
        with urllib.request.urlopen(BASE + "/api/status?" + urllib.parse.urlencode({"token": token}), timeout=1) as resp:
            online = resp.status == 200
    except (OSError, urllib.error.URLError):
        online = False
    if not online:
        subprocess.run(["/bin/launchctl", "kickstart", command], check=True, capture_output=True, text=True)
    wait_for_server(token)
    notebook_path = urllib.parse.quote(relative.as_posix(), safe="/")
    check_url = BASE + "/api/contents/" + notebook_path + "?" + urllib.parse.urlencode({"token": token, "content": "0"})
    with urllib.request.urlopen(check_url, timeout=5) as response:
        if response.status != 200:
            raise RuntimeError("Jupyter cannot access the selected notebook.")
    return BASE + "/lab/tree/" + notebook_path + "?" + urllib.parse.urlencode({"token": token})


if __name__ == "__main__":
    try:
        if len(sys.argv) != 2:
            raise ValueError("Usage: open-notebook.py <file.ipynb>")
        print(open_notebook(sys.argv[1]), flush=True)
    except Exception as error:
        print(f"ColabStudio: {error}", file=sys.stderr)
        sys.exit(1)
