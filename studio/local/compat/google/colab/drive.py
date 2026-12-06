"""Local-only google.colab.drive compatibility for ColabStudio.

Never use this package on hosted Google Colab. No Google API authentication occurs.
"""
import json
import os
from pathlib import Path

CONFIG = Path.home() / ".config/colabstudio/drive-mappings.json"
ROOT = Path("/content/gdrive")


def mount(mountpoint="/content/gdrive", force_remount=False, timeout_ms=120000, readonly=False):
    """Expose configured local folders under the notebook's Drive mountpoint."""
    target = Path(mountpoint)
    if target != ROOT:
        raise ValueError(f"ColabStudio supports only {ROOT}; got {target}")
    if not CONFIG.is_file():
        raise RuntimeError(
            f"ColabStudio Drive is not configured. Open the menu bar app → "
            f"Configure Drive Mappings… and add local folders. Configuration: {CONFIG}"
        )
    mappings = json.loads(CONFIG.read_text(encoding="utf-8"))
    if not isinstance(mappings, list) or not mappings:
        raise RuntimeError("No Drive mappings configured. Add folders in ColabStudio → Configure Drive Mappings…")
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
