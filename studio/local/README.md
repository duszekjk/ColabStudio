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
