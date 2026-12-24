# Local ColabStudio menu bar app

This installation reuses the already tested repository `.venv` and runs Jupyter
under the signed-in macOS user. It starts **at login**, not before login or
FileVault unlock. The remote gateway is not yet configured.

1. Stop the manually started Jupyter with Ctrl-C.
2. Run `bash studio/local/install.sh` from the repository root.
3. In the menu bar, select **Copy local Colab URL** and paste it into Google
   Colab's **Connect to local runtime**.
4. Start, Stop and Restart operate on the same launchd Jupyter job.
5. The token is stored locally in `~/.config/colabstudio/jupyter-token`,
   accessible only to your macOS user. Do not share the token URL.
6. Automatic runtime mode uses **performance** from midnight through 7 a.m.
   After 7 a.m. it uses **background** while the display is awake and switches
   to **balanced** when macOS reports that the display has gone to sleep. Waking
   the display returns to background mode. The menu bar's **Runtime mode** menu can select
   performance, balanced, or background for 24 hours, then returns to automatic.
   Jupyter sets `COLABSTUDIO_MODE` when it starts, but that environment value
   is only a snapshot: an already-running kernel does not receive later changes.
   For live updates, reread `~/.config/colabstudio/runtime-mode` whenever your
   notebook needs the current mode. The menu bar app
   applies macOS's background scheduling policy to Jupyter and its child
   processes in background mode, and restores normal scheduling in performance
   or balanced mode. It reapplies policy every five seconds so new kernels are
   included; switching modes does not restart Jupyter. Background policy asks
   macOS to favor interactive work, while notebook tasks continue to run.
   Balanced currently restores normal macOS process scheduling, like performance;
   notebooks can choose a middle worker count for balanced mode in the example.
   These settings are scheduling preferences, not strict CPU or memory quotas. Notebooks
   can use the mode to tune their own worker counts, for example:

   ```python
   from pathlib import Path
   import os

   MODE_FILE = Path.home() / ".config/colabstudio/runtime-mode"
   def colabstudio_mode():
       try:
           return MODE_FILE.read_text().strip()
       except OSError:
           return os.environ.get("COLABSTUDIO_MODE", "background")

   mode = colabstudio_mode()  # Call again when you need the latest mode.
   if mode == "performance":
       workers = os.cpu_count() or 1
   elif mode == "background":
       workers = max(1, (os.cpu_count() or 2) // 4)
   else:  # balanced
       workers = max(1, (os.cpu_count() or 2) // 2)
   ```

   The same explanation and a copyable live-read example are available from **Runtime
   mode help…** in the menu bar.
   Automatic presence detection and an iPhone Shortcut endpoint are not yet
   configured; leaving home currently requires the manual performance override.

This is not the separate dedicated-account `studio/install.sh` service.
Do not install both services on port 8888. The runtime binds to loopback only;
remote domain access is not yet enabled. Future gateway access should control
this same Jupyter job, not create a second runtime.

Diagnostics:
```bash
launchctl print "gui/$(id -u)/com.colabstudio.local"
tail -50 ~/Library/Logs/ColabStudio/jupyter-error.log
```

The **Show Logs & Controls…** menu item opens a native window, hidden by default,
with Start/Stop/Restart, local connection controls, and selectable Jupyter stdout,
Jupyter stderr and menu bar error logs. Logs refresh every two seconds while the
window is open; they can be copied for troubleshooting. The installer can now
stop and replace its own managed Jupyter service without requiring manual bootout.

**Local Colab compatibility:** Google Colab's hosted-only `google.colab.drive.mount`
is not provided by a standard local Jupyter kernel. Use a local Google Drive
for desktop folder, or an authenticated Drive API client, and keep paths
configurable between local and hosted execution.

## Unchanged notebooks and local Drive mappings

The local virtual environment provides `from google.colab import drive`.
In the menu bar, open **Configure Drive Mappings…**, select a local directory,
and enter its notebook-visible path relative to `MyDrive` (e.g. `Projects/Photos`).
Mappings are saved at `~/.config/colabstudio/drive-mappings.json`. Restart the
notebook kernel after installing this shim. Then existing `drive.mount('/content/gdrive')`
calls expose those directories as symlinks. Reads and writes go directly to the
mapped local folder, including checkpoints; no files are copied.

The first time, macOS may require creating the notebook's conventional mount
directory. Run the following in Terminal **once**, then rerun the notebook:
```bash
sudo mkdir -p /content/gdrive/MyDrive
sudo chown -R "$(id -un)" /content/gdrive
```
Only do this if `/content/gdrive` is not used by another application.
The picker selects directories but cannot bypass macOS privacy permissions for
the separately launched Python process. Grant filesystem access to that process
if macOS requires it. This shim implements `drive.mount` and
`drive.flush_and_unmount`, not the complete hosted Colab API.
Unmapped paths remain ordinary missing paths. Mapping updates never replace
existing files or directories; remove old symlinks before remapping a path.


## Open .ipynb files from Finder

The local macOS app registers as a Jupyter Notebook document handler. After
updating the checkout and rerunning `bash studio/local/install.sh`, right-click
any `.ipynb` in Finder and select **Open With → ColabStudio**. To make
double-clicks use ColabStudio, select the file, use **Get Info → Open with →
ColabStudio → Change All**.

Files inside `~/Notebooks` open directly. For external folders the opener
creates a uniquely named symlink inside `~/Notebooks/.colabstudio-opened` to
the containing directory, so no notebook content is copied or moved. Edits
therefore affect the original notebook. The Jupyter server must have permission
to access that directory; additional macOS privacy permission may be needed.
Symlink access is subject to Jupyter's file contents manager restrictions.
The native app starts its existing launchd-managed runtime if it is stopped,
then opens JupyterLab in the default browser. It never automatically runs cells.

The Finder document association is optional and does not change the default
handler until you explicitly select **Change All**.
