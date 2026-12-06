"""Local-only google.colab.drive compatibility for ColabStudio.

Never use this package on hosted Google Colab. No Google API authentication occurs.
"""
import json
import os
import re
from pathlib import Path

CONFIG = Path.home() / ".config/colabstudio/drive-mappings.json"
ROOT = Path("/content/gdrive")
DISCOVERED = CONFIG.with_name("unmapped-paths.json")


def _record_unmapped(path):
    """Record failed notebook accesses without changing their exceptions."""
    if not path:
        return
    path = str(path)
    prefix = str(ROOT / "MyDrive") + "/"
    if not path.startswith(prefix):
        return
    relative = path[len(prefix):].strip("/")
    if not relative or ".." in Path(relative).parts:
        return
    try:
        mappings = json.loads(CONFIG.read_text()) if CONFIG.exists() else []
        if any(relative == m["googlePath"] or relative.startswith(m["googlePath"].rstrip("/") + "/") for m in mappings):
            return
        previous = json.loads(DISCOVERED.read_text()) if DISCOVERED.exists() else []
        if relative not in previous:
            previous.append(relative)
            temp = DISCOVERED.with_suffix(".tmp")
            temp.write_text(json.dumps(sorted(previous), indent=2))
            temp.replace(DISCOVERED)
        print(f"ColabStudio: Unmapped Google Drive path: {relative}. Open Configure Drive Mappings…")
    except (OSError, ValueError, KeyError, TypeError):
        pass


def _watch_notebook_errors():
    """Observe missing files reported by IPython after a cell fails."""
    try:
        from IPython import get_ipython
        shell = get_ipython()
        if shell is None or getattr(shell, "_colabstudio_drive_watcher", False):
            return
        def after_cell(result):
            error = result.error_in_exec or result.error_before_exec
            if not isinstance(error, (FileNotFoundError, NotADirectoryError)):
                return
            filename = getattr(error, "filename", None)
            if filename:
                _record_unmapped(filename)
            else:
                # Some libraries omit filename and put the path in the message.
                match = re.search(r"/content/gdrive/MyDrive/[^\\s'\\\"]+", str(error))
                if match:
                    _record_unmapped(match.group(0))
        shell.events.register("post_run_cell", after_cell)
        shell._colabstudio_drive_watcher = True
    except ImportError:
        pass


def mount(mountpoint="/content/gdrive", force_remount=False, timeout_ms=120000, readonly=False):
    """Expose configured local folders under the notebook's Drive mountpoint."""
    target = Path(mountpoint)
    if target != ROOT:
        raise ValueError(f"ColabStudio supports only {ROOT}; got {target}")
    if not CONFIG.is_file():
        _watch_notebook_errors()
        raise RuntimeError(
            f"ColabStudio Drive is not configured. Open the menu bar app → "
            f"Configure Drive Mappings… and add local folders. Configuration: {CONFIG}"
        )
    _watch_notebook_errors()
    mappings = json.loads(CONFIG.read_text(encoding="utf-8"))
    if not isinstance(mappings, list) or not mappings:
        raise RuntimeError("No Drive mappings configured. Add folders in ColabStudio → Configure Drive Mappings…")
    # A parent symlink followed by a child mapping would write into the
    # original source directory. Refuse overlaps until a safe overlay exists.
    paths = [item["googlePath"].strip("/") for item in mappings]
    for i, first in enumerate(paths):
        for second in paths[i + 1:]:
            if first == second or first.startswith(second + "/") or second.startswith(first + "/"):
                raise RuntimeError(
                    f"Overlapping Drive mappings are unsafe: {first!r} and {second!r}. "
                    "Configure non-overlapping folders."
                )
    base = ROOT / "MyDrive"
    try:
        base.mkdir(parents=True, exist_ok=True)
    except PermissionError as exc:
        raise RuntimeError(
            "Cannot create /content/gdrive/MyDrive. On macOS, run once: "
            "sudo mkdir -p /content/gdrive/MyDrive && "
            "sudo chown -R $(id -un) /content/gdrive"
        ) from exc
    for item in mappings:
        relative = item["googlePath"]
        local = Path(item["localPath"]).expanduser()
        parts = Path(relative).parts
        if not relative or relative.startswith("/") or any(p in (".", "..") for p in parts):
            raise ValueError(f"Unsafe Google Drive mapping: {relative!r}")
        if not local.is_dir():
            raise FileNotFoundError(f"Mapped local folder missing or inaccessible: {local}")
        link = base.joinpath(*parts)
        if not link.resolve(strict=False).is_relative_to(base.resolve()) and not link.is_symlink():
            raise RuntimeError(f"Mapping would escape MyDrive: {link}")
        link.parent.mkdir(parents=True, exist_ok=True)
        if link.is_symlink():
            if link.resolve() == local.resolve():
                continue
            raise RuntimeError(f"Existing mapping conflicts with {link}; remove it manually")
        if link.exists():
            raise RuntimeError(f"Refusing to overwrite existing directory or file: {link}")
        link.symlink_to(local, target_is_directory=True)
    print(f"ColabStudio: mounted {len(mappings)} local folder mapping(s) at {ROOT}")


def flush_and_unmount(timeout_ms=120000):
    """Remove only symlinks that match currently configured mappings."""
    if not CONFIG.is_file():
        return
    for item in json.loads(CONFIG.read_text(encoding="utf-8")):
        link = ROOT / "MyDrive" / item["googlePath"]
        if link.is_symlink() and link.resolve() == Path(item["localPath"]).expanduser().resolve():
            link.unlink()
