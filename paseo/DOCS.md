# Paseo

[Paseo](https://paseo.sh) is a self-hosted control plane for coding agents. This add-on runs the
official Paseo daemon (the npm packages behind the image `ghcr.io/getpaseo/paseo`) with its
bundled web UI and adds the **Claude Code**, **Codex**, **OpenCode**, **Grok** and **agy** (Google Antigravity) CLIs, so you can start and
supervise agents from:

- the **Paseo** entry in the Home Assistant sidebar,
- any browser at your public HTTPS address (e.g. `https://paseo.example.com`),
- the **Paseo iPhone / Android app**.

Requires Home Assistant Supervisor 2026.04 or newer, which is the first release that builds an app
from the base image in its Dockerfile instead of `build.yaml`.

## How it fits together

```
iPhone app / browser ──HTTPS──> reverse proxy (NPM) ──HTTP──> add-on :6767 (daemon + web UI + /ws)
HA sidebar ──ingress──> add-on :8099 (wrapper page) ──iframe──> https://paseo.example.com
```

The Paseo web app uses absolute paths and can't be served under Home Assistant's ingress
prefix, so the sidebar panel is a small page that frames `external_url`. The web UI therefore
needs to be reachable over HTTPS through a reverse proxy (below).

The web UI comes pre-configured for this add-on's daemon:

- **Sidebar** — opens connected, no password prompt (the panel is only reachable by logged-in
  Home Assistant admins and hands the password to the web UI in the URL fragment).
- **Browser** (`https://paseo.example.com`) — a browser with no saved hosts is sent to a short
  setup page with the server filled in; enter the password once and it is remembered. After a reinstall or password change the
  browser is sent back to the password page automatically (or open
  `https://paseo.example.com/paseo-setup.html`).

## Upgrading Paseo

The Paseo daemon and the agent CLIs are **not** part of the add-on image. They are installed
into the add-on's persistent storage every time it starts, so moving to a new Paseo release is an
option change rather than a new add-on version — and the add-on's own version only changes when
something about the add-on itself (a new tool, a fix) does.

| `paseo_version` | `auto_update` | What a restart does |
| --- | --- | --- |
| `latest` or `beta` | on (default) | Installs the newest published version. Upgrades therefore happen on the next add-on start: a Home Assistant restart, a host reboot, or a manual **Restart**. |
| `latest` or `beta` | off | Keeps the version that is installed. "Latest" is resolved once, when there is nothing installed yet. |
| an exact version (`0.10.1`) | either | Keeps that version. |

To upgrade on your own schedule, turn `auto_update` off and set `paseo_version` to the version you
want (or turn it back on and restart) — either way, **Settings → Add-ons → Paseo → Restart** is the
only step. The log says what happened:

```
[paseo-addon] Installing Paseo 0.10.1 (npm downloads about 500 MB; a few minutes).
[paseo-addon] Paseo 0.10.1 is ready (/data/paseo-app/current).
```

A version that cannot be installed is reported as an error and the add-on keeps running the version
it already had, so a bad release cannot take the add-on down. **Rolling back** is the same as
upgrading: set `paseo_version` to the previous version (e.g. `0.9.2`) and restart. The current and
the previously installed version are kept, so that is immediate; anything older is fetched again
from npm.

Paseo's state (workspaces, agent sessions, settings) lives in `/data/home` and is unaffected by any
of this. Claude Code, Codex, OpenCode, Grok and agy follow `auto_update` as well: with it on they move to their
newest releases on every start, with it off they are installed when missing and then left alone.
Grok's login and config stay in `~/.grok` across those updates. Grok publishes Linux builds for
x86_64 and arm64 (this add-on's architectures). On any other architecture the log says Grok was
skipped and the add-on still starts.
agy is installed with Google's own installer (`https://antigravity.google/cli/install.sh`) into
`~/.local/bin/agy`; its login and settings (`~/.gemini`) are left alone. Google publishes Linux builds
for x86_64 and arm64; any other architecture is skipped with a log line. A failed agy install is
logged as a warning and never stops the daemon. `auto_update` off does not pin agy: it is installed
when missing and then left alone by the add-on, but agy updates itself when it runs. With
`auto_update` on, the add-on only replaces agy with a newer published version, never with an older
one.

## Password

Leave `password` empty on install. On first start the add-on generates a random password and
saves it back to this add-on's **Configuration** tab, where you can view or change it. Every
client (web UI, sidebar, phone app) asks for it once. To rotate it, enter a new value (or clear
the field to generate a fresh one) and restart the add-on.

The password is only ever kept in Home Assistant's add-on options (and hashed by Paseo); it is
never written to the add-on's git repository.

## Reverse proxy (Nginx Proxy Manager)

Create a **Proxy Host**:

- Domain: `paseo.example.com`
- Forward: `http` → your Home Assistant host IP, port `6767`
- **Websockets Support**: on
- SSL: a Let's Encrypt certificate, **Force SSL** on
- Advanced → Custom Nginx configuration:

  ```nginx
  proxy_buffering off;
  proxy_read_timeout 3600s;
  proxy_send_timeout 3600s;
  client_max_body_size 100m;
  ```

Then set the add-on options `external_url: https://paseo.example.com` and
`hostnames: [paseo.example.com]`, and restart the add-on. Check it with
`curl https://paseo.example.com/api/health` (this endpoint needs no password).

## iPhone app

1. Install **Paseo** from the App Store.
2. **Settings → Add host → Direct connection**.
3. Host `paseo.example.com`, port `443`, **Use SSL** on.
4. Enter the password from the add-on's Configuration tab.

The Paseo relay is disabled; the app connects straight to your HTTPS address.

## Logging in to the agents

Paseo runs the agent CLIs as the `paseo` user with its own home directory in the add-on's
persistent storage, so each agent needs to be logged in once:

- **Claude Code** — open a terminal in Paseo and run `claude`, then `/login`. Alternatively run
  `claude setup-token` anywhere and paste the token into `claude_code_oauth_token`, or set
  `anthropic_api_key`.
- **Codex** — in a Paseo terminal run `codex login --device-auth`, or set `openai_api_key` (the
  add-on runs `codex login --with-api-key` for you on start).
- **OpenCode** — in a Paseo terminal run `opencode auth login` and pick a provider.
- **Grok** — needs a SuperGrok or X Premium+ subscription. In a Paseo terminal run
  `grok login --device-auth` and open the link it prints on a machine with a browser (the add-on
  terminal has none). For scripts, set `XAI_API_KEY` (from the [xAI console](https://console.x.ai))
  in the `env_vars` option instead. The login is stored in `~/.grok` (`/data/home/.grok`).
- **agy** (Antigravity) — in a Paseo terminal run `agy login --no-browser`, open the URL it prints on a
  machine with a browser and paste the authorization code back. `agy login --status` checks the
  sign-in. The login and settings are kept under `~/.gemini` (`/data/home/.gemini`).

Logins survive restarts and add-on updates.

## Extra tools

The image includes `git`, `gh` (GitHub CLI), the OpenSSH client (`ssh`, `scp`, `ssh-keygen`),
`jq`, `yq`, `ripgrep`, `tree`, `wget`, `nano`, `vim`, a C/C++ toolchain (`build-essential`: `gcc`,
`g++`, `make`, for native npm/pip modules), Node.js, Bun (`bun`/`bunx`), Python 3
(`python`/`python3`, with `venv` and `pip`), `uv`/`uvx` (other Python versions via
`uv python install`) and FFmpeg (`ffmpeg`, `ffprobe`). OpenCV for the system Python (`import cv2`,
with NumPy) is part of the image; the agent CLIs are installed on start, into the persistent
home (Grok in `~/.grok/bin`, agy in `~/.local/bin`, the others under `~/.npm-global`). The system Python is externally managed, so `pip install` only works inside a virtualenv
(`python -m venv .venv` or `uv venv`); for CLI tools use `uv tool install`. To use the system
OpenCV from a virtualenv, create it with
`python -m venv --system-site-packages .venv` (or `uv venv --system-site-packages`); otherwise
`pip install opencv-python-headless` inside it.
Log in to GitHub once from a Paseo terminal with `gh auth login` (add `gh auth setup-git` to use
it for `git push`); the login persists.
For `git` over SSH or `ssh` to other machines, create a key once with `ssh-keygen -t ed25519`;
it lives in `~/.ssh` (`/data/home/.ssh`) and persists, as do `~/.ssh/config` and `known_hosts`.

Anything else you install **into your home directory** from a Paseo terminal survives restarts
and add-on updates, and is on `PATH` for terminals and agents:

| Install with | Lands in |
| --- | --- |
| `curl … \| sh` installers (e.g. rtk: `curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh \| sh`), `uv tool install` | `~/.local/bin` |
| `cargo install` (install Rust first with rustup: `curl https://sh.rustup.rs -sSf \| sh`; it also lives in the home directory) | `~/.cargo/bin` |
| `npm install -g` | `~/.npm-global/bin` |
| `bun add -g` | `~/.bun/bin` |

### System packages and sudo

Agents and terminals still run as the `paseo` user, but that user has **passwordless `sudo`**, so
they can install system (Debian) packages:

```sh
sudo apt-get update            # the image ships without package lists
sudo apt-get install -y kicad
```

**This is root inside the add-on container.** Any agent, including one running with bypass
permissions (no confirmation prompts), can change anything in the container, read everything it
can read (the Paseo password and API keys in its environment, `/data`, `/share`) and install or
run any software. It is not a privileged add-on and gets no extra Home Assistant access, but
treat every agent as having full control of this container.

Packages installed by hand with `sudo apt-get install` live in the container image layer, so they
are **lost when the add-on is updated or rebuilt** (a plain restart keeps them). What persists is
`/data` (including the home directory `/data/home`, see **Storage**) and `/share`. To keep system
packages across updates, list them in the `apt_packages` option; they are installed with
`apt-get` on every start, before the daemon launches:

```yaml
apt_packages:
  - kicad
  - graphviz
```

Names must be Debian package names (lowercase letters, digits and `+ - .`); anything else is
skipped with an error in the log. A failed install is logged and does not stop the add-on from
starting. Every start runs `apt-get update` first, so the add-on needs internet access at start
when this option is not empty.

## Options

| Option | Default | Description |
| --- | --- | --- |
| `paseo_version` | `latest` | Paseo version or dist-tag to run (see **Upgrading Paseo**). |
| `auto_update` | `true` | Re-resolve `paseo_version` and the agent CLIs (including Grok and agy) on every start. |
| `password` | *(generated)* | Password all clients must use. Empty = generate and save one. |
| `external_url` | `https://paseo.mbarclay.org` | HTTPS address of the daemon; the sidebar panel frames it. |
| `hostnames` | `[paseo.mbarclay.org]` | Extra `Host` headers the daemon accepts (DNS-rebinding guard). IPs and `localhost` are always allowed. |
| `trusted_proxies` | `loopback, 172.30.32.0/23` | Proxies whose `X-Forwarded-*` headers are trusted (the HA add-on network, where NPM's traffic arrives from). |
| `workspace_dir` | `/share/paseo` | Directory the daemon starts in; put repositories here (also visible to other add-ons via `/share`). |
| `claude_code_oauth_token` | | Optional `CLAUDE_CODE_OAUTH_TOKEN` for Claude Code. |
| `anthropic_api_key` | | Optional `ANTHROPIC_API_KEY`. |
| `openai_api_key` | | Optional OpenAI key for Codex. |
| `env_vars` | `[]` | Extra environment variables for the daemon, agents and terminals (see below). |
| `apt_packages` | `[]` | Debian packages installed with `apt-get` on every start (see **System packages and sudo**). |

### Environment variables

Use `env_vars` to pass any other environment variable to Paseo and everything it runs (agents,
terminals, workspace scripts), for example a different API endpoint, a model default or a token
for a CLI tool. In the **Configuration** tab (YAML mode):

```yaml
env_vars:
  - name: ANTHROPIC_BASE_URL
    value: https://llm-gateway.example.com
  - name: GITHUB_TOKEN
    value: ghp_...
  - name: DISABLE_TELEMETRY
    value: "1"
```

Restart the add-on to apply changes. Names must be letters, digits and `_` (not starting with a
digit). Entries override the add-on's own settings, except `HOME`, `SHELL`, `PATH`,
`PASEO_APP_ROOT`, `PASEO_HOME`, `PASEO_LISTEN`, `PASEO_PASSWORD` and `SUPERVISOR_TOKEN`, which are
skipped with a warning in the log. Values are shown in plain text in the Configuration tab
(unlike the dedicated key options above), and agents can read them like any other environment
variable.

## Storage

- `/data/home` — Paseo state (`.paseo`), agent logins and config (`.claude`, `.codex`,
  `.config/opencode`, `.grok`, `.gemini`), the agent CLIs (`.npm-global`, Grok's binary under `.grok/bin`
  and agy's under `.local/bin`),
  the npm download cache (`.npm`) and other caches. Included in add-on backups; treat backups as sensitive.
- `/data/paseo-app` — the installed Paseo daemon, one directory per version plus a `current`
  symlink. The current and the previously installed version are kept; older ones are removed on the
  next start.
- `/share/paseo` — default workspace for your repositories. Whenever the server has no workspaces
  (first start, or after removing every project) it is registered as a "Home Assistant"
  workspace at the next start, so **Add project → New directory** offers it as the parent folder.
  To use another parent, type its absolute path (e.g. `/share/code`) in that picker.

## Security notes

- Port 6767 is published on your LAN and is protected by the password; password auth protects
  access but does not encrypt traffic, so use the HTTPS address from outside your network.
- The static web UI files load before login by design; all API and WebSocket traffic requires
  the password.
- Agents can run arbitrary commands inside this add-on's container with access to `/share`, and
  have passwordless `sudo` (root inside the container; see **System packages and sudo**).
  They inherit the daemon's environment, which includes the Paseo password and any agent API
  keys you set (Paseo reads its password only from the environment); the Supervisor API token is
  removed before the daemon starts.
- Microphone/clipboard features may be blocked inside the sidebar frame; use the panel's
  **Open in new tab** link (or the phone app) when you need them.
