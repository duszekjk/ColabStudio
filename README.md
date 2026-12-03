# ColabStudio

Secure, single-user Jupyter runtime on an Apple Silicon Mac Studio, with a browser-accessible JupyterLab gateway and SSH-forwarded Google Colab access.

## Design

- **Mac Studio:** a standard macOS user `jupyter` runs an admin-installed JupyterLab/Notebook environment. The runtime binds only to its private LAN address. Firewall restrictions **must** limit port 8888 to the web server; do not forward this port on your router.
- **Web server:** independent Django login with an ASGI HTTP/WebSocket gateway, hosted behind existing Apache TLS. Every HTTP request and WebSocket upgrade is authenticated. The gateway sends an upstream Jupyter token; clients never receive the token.
- **Colab:** SSH local port forwarding to the web server's restricted SSH tunnel account, connecting directly to Jupyter through the LAN. Uses Jupyter token obtained securely from Mac Studio, not the Django gateway.
- **Libraries:** inventory-driven, staged Colab package compatibility; updates are never automatically applied to the live environment.

**Security boundary:** Anyone authorized to access Jupyter can execute arbitrary code as the `jupyter` macOS account. Do not reuse the administrator account or make writable site-packages available to it. Do not host this service for untrusted users. Use a unique Django admin password, add MFA at an upstream identity provider before public exposure, and limit account access to allowlisted staff users.

## Install order

1. On Mac Studio, create a standard user named `jupyter` in System Settings (or choose a distinct name). Log in to that account once, then return to your administrator account.
2. From an admin shell on Mac Studio, clone the repo and run `bash studio/install.sh`. Enter its LAN IP address at the prompt. The installer uses a dedicated admin-owned virtual environment at `/opt/colabstudio/venv`, a long-lived token, and a launchd daemon running as `jupyter`. It does **not** disable FileVault, macOS authentication, Jupyter XSRF checks, or OS firewalls. This script prompts for `sudo`; review it before executing.
3. On the web server, clone the repo and run `bash gateway/install.sh`. Enter the Mac Studio LAN IP address and the public hostname. It creates a separate Python environment, Django database, `.env`, an ASGI gateway service, an Apache vhost template, and an SSH tunnel account setup script. You must enable Apache vhost and TLS using your existing certificate mechanism.
4. Copy the Jupyter token from `/etc/colabstudio/jupyter-token` on Mac Studio to `/etc/colabstudio-gateway/jupyter-token` on the web server **through an administrator-controlled channel**, e.g. SSH with a secure transfer. The gateway service owner needs read permission. Restart `colabstudio-gateway`.
5. Create a Django staff user with `sudo -u colabstudio /opt/colabstudio-gateway/venv/bin/python gateway/manage.py createsuperuser --settings=authsite.settings` from the web-server checkout; run the command with the environment loaded from `/etc/colabstudio-gateway/gateway.env` (example in installer output). Enable MFA using a verified front-end before exposing this publicly.
6. Configure DNS `jupyter.duszekjk.com`, TLS, Apache proxy, SSH restriction, and a Mac Studio firewall allowlist. Run `bash gateway/check.sh` and `bash studio/check.sh` locally. Test login/logout, WebSocket denial, and Colab separately.
7. On your personal Mac, use `client/install.sh` to install a reconnecting SSH tunnel. Colab local runtime URL is `http://127.0.0.1:8888/?token=...`. Do **not** install SSH credentials on university/public computers; use the browser JupyterLab URL there.

### Important limitations

- These are deployment scaffolds for a two-host environment. **Not deployed or end-to-end verified** against your Mac Studio, DNS, Apache layout, or firewall. Do not expose publicly until the verification checklist passes.
- A dedicated non-admin account cannot be treated as a sandbox against malicious notebooks. The notebooks can write the account's data and reach its permitted network destinations.
- The gateway's login is intentionally distinct from the existing websites. It does not import their user tables.
- SSH forwarding through the web server requires a running sshd on the web server, but the Mac Studio does not need sshd enabled.
- A Colab-compatible Python environment is only approximate on macOS ARM64, especially Linux/CUDA-specific packages. Record differences; do not blindly pip-install Colab's complete freeze.
- Google Colab may require manually selecting “Connect to local runtime” after a page reload. Colab's `drive.mount()` is not supported in the same way as in Google's hosted runtime.

## Local-only configuration and secrets

Installer prompts request LAN addresses and user names. Neither placeholder nor real IP addresses are included in source files; configuration goes in local `/etc` files and is never tracked. `.gitignore` also excludes `.env`, secrets, logs, and Python artifacts.

## Test plan

- `python3 -m unittest discover -s tests -v` checks the routing guard (including WebSocket paths) without services.
- Test an anonymous browser HTTP request and WebSocket upgrade: neither must reach Jupyter.
- Test Django login, then kernel creation, execute, and WebSocket messages.
- Expire/logout the Django session: new HTTP and WebSocket connections must be rejected. Existing kernel connections may require active termination.
- Verify only the web server can reach Mac Studio port 8888; reject all other LAN clients.
- Verify SSH key restrictions with a forbidden destination and interactive shell attempt.
- Reboot both hosts and test service recovery, including after unlocking FileVault.

## References

- https://research.google.com/colaboratory/local-runtimes.html
- https://jupyter-server.readthedocs.io/en/stable/operators/security.html
- https://httpd.apache.org/docs/current/mod/mod_proxy.html
