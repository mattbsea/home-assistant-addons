# Changelog

## 1.9.0

### Added
- agy (Google Antigravity CLI) is installed on start into the persistent home at `~/.local/bin/agy`
  (already on `PATH` for the daemon, agents and login shells), the same way Grok is. The installer is
  Google's own (`https://antigravity.google/cli/install.sh`), run with a throwaway `HOME` so it cannot
  edit the real shell profiles; the binary is moved into place only after it succeeds. It follows
  `auto_update` (a newer published version when on, leave an existing install alone when off; agy
  also updates itself when it runs) and a failure is logged
  without stopping the daemon. Linux x86_64 and arm64 are installed; anything else is skipped with a
  log line. `~/.gemini` is left in place. Sign in from a Paseo terminal with `agy login --no-browser`.

## 1.8.0

### Added
- Grok (xAI Grok Build, the `grok` CLI Paseo drives) is installed on start into the persistent home
  at `~/.grok/bin/grok`, the same way Claude Code, Codex and OpenCode are. The installer is xAI's
  own (`https://x.ai/cli/install.sh`); it follows `auto_update` (latest stable when on, leave an
  existing install alone when off) and a failure is logged without stopping the daemon. Linux
  x86_64 and arm64 are installed; any other architecture is skipped with a log line. Login and
  config already in `~/.grok` are left in place. `~/.grok/bin` is on `PATH` for the daemon, agents
  and login shells. Signing in needs a SuperGrok or X Premium+ subscription; from a Paseo terminal
  run `grok login --device-auth`.

## 1.7.0

### Added
- `sudo` is installed and the `paseo` user (agents and terminals) has passwordless sudo, so agents
  can `sudo apt-get install` software. This is root inside the container only: the add-on is still
  not privileged and has no new Home Assistant permissions. See **System packages and sudo** in
  the documentation, including what this means for agents running with bypass permissions.
- `apt_packages` option: Debian packages installed with `apt-get` on every start, so they survive
  add-on updates (packages installed by hand are lost when the image is rebuilt). Names are
  validated, and a failed install is logged without stopping the daemon from starting.

## 1.6.1

### Fixed
- `auto_update: false` was ignored (jq's `//` turned `false` into `true`), so every start upgraded
  Paseo and the agent CLIs regardless of the setting.
- A failed install at start no longer stops the add-on: it starts the daemon bundled with the image
  and logs a warning, instead of restarting in a loop.
- npm's download cache is kept in a temporary directory rather than `/data/home/.npm`, so it no
  longer grows every backup or leaves root-owned files in the `paseo` home.
- Installing an agent CLI can no longer swallow the stdin of the loop that installs the others.

## 1.6.0

### Added
- `paseo_version` option: the Paseo version or dist-tag (`latest`, `beta`) to run, installed into the
  add-on's persistent storage on start. Upgrading or rolling back is now an option change plus a
  restart, instead of a new add-on version for every upstream release.
- `auto_update` option (default on): re-resolve `paseo_version`, and upgrade Claude Code, Codex and
  OpenCode, on every start. With it off, a dist-tag keeps the version that is installed.

### Changed
- The daemon and the agent CLIs are installed at start (`install.sh`) instead of being baked into
  the image. The first start after an upgrade downloads about 500 MB from npm, and a broken release
  now leaves the add-on running the version it already had.
- `build.yaml` is gone: Supervisor deprecates it (2026.04 and newer build from the base image in the
  Dockerfile), so the base image and the OCI labels moved into the Dockerfile. **Requires Supervisor
  2026.04 or newer.**

## 1.5.0

### Added
- FFmpeg (`ffmpeg`, `ffprobe`) and OpenCV for the system Python (Debian's `python3-opencv`,
  `import cv2`, with NumPy). Virtualenvs see it only when created with `--system-site-packages`;
  otherwise `pip install opencv-python-headless` inside the venv.

## 1.4.0

### Added
- `env_vars` option: set extra environment variables (name/value pairs) from the add-on's
  Configuration tab; the daemon, agents and terminals inherit them.
- `yq`, `tree`, `wget`, `nano`, `vim` and `build-essential` (`gcc`, `g++`, `make`), matching the
  Claude Terminal add-on's tools.
- The OpenSSH client (`ssh`, `scp`, `ssh-keygen`) is installed explicitly instead of relying on
  the base image; keys and config in `~/.ssh` persist. No SSH server is included.

## 1.3.0

### Added
- Bun (`bun`/`bunx`) in the image; `bun add -g` packages land in `~/.bun/bin`, which persists and
  is on `PATH` for terminals, agents and login shells.
- Python 3 (Debian's `python3` with `venv` and `pip`; `python` points to it).

### Changed
- Claude Code, Codex and OpenCode are no longer pinned: each build installs their latest versions
  (as it does for uv and Bun). Updating the add-on rebuilds these layers.

## 1.2.2

### Fixed
- The daemon, terminals and agents ran with `HOME=/home/paseo` (gosu resets `HOME` from
  `/etc/passwd`), an ephemeral directory: `~`, `~/.gitconfig`, `~/.ssh` and tools installed to
  `~/.local/bin` were lost on update. The `paseo` account's home is now `/data/home`.

## 1.2.1

### Added
- `uv`/`uvx` in the image; `uv tool install` tools and uv-managed Pythons persist in the home
  directory.

### Fixed
- DOCS: rtk installs with its curl script (to `~/.local/bin`); `cargo install` needs Rust from
  rustup first. Dropped the `pipx` mention (not installed).

## 1.2.0

### Added
- GitHub CLI (`gh`) from GitHub's apt repository; its login persists under `/data/home/.config/gh`.
- Tools you install yourself from a Paseo terminal now persist and are on `PATH` for terminals,
  agents and login shells: `~/.local/bin` (curl installers, `uv tool`, `pipx`), `~/.cargo/bin`
  (`cargo install`) and `~/.npm-global/bin` (`npm i -g`, via `NPM_CONFIG_PREFIX`).

## 1.1.4

### Changed
- The default "Home Assistant" workspace (`workspace_dir`) is now registered on every start when
  the daemon has no workspaces at all, instead of only once. Removing every project previously
  left "Add project → New directory" with an empty parent picker again.

## 1.1.3

### Fixed
- A browser configured before a reinstall (or a password change) kept a stale saved server it
  could neither use nor fix, because the setup redirect only fired when no hosts were saved.
  The web UI now checks the saved connection for its own address on load: if there is none, the
  daemon rejects its password, or the server id changed, it goes to the password page, which
  replaces the stale entry.

## 1.1.2

### Fixed
- "Add project → New directory" did nothing on a fresh install: its parent-directory picker only
  lists existing workspaces (its search is confined to the daemon's home, which holds only
  dotfiles), so it was empty. On first start the add-on now registers `workspace_dir`
  (`/share/paseo`) as a "Home Assistant" workspace, which then appears as the parent to create
  new project directories in. Typing an absolute path (e.g. `/share/other`) in the picker also
  offers it as a parent.

## 1.1.1

### Changed
- Removed the setup page's "Skip" link: once skipped there was no way back to the password
  prompt. A browser with no saved hosts now always gets the prompt, and the page can be
  reopened any time at `/paseo-setup.html`.

## 1.1.0

### Added
- The web UI now configures itself for this add-on's daemon out of the box. Paseo's web app
  only auto-connects to the daemon that served it when no password is set, so a fresh install
  showed an empty "add host" screen. The image now ships `/paseo-setup.html`, which saves the
  same-origin daemon (endpoint, TLS, password) into the app's saved hosts and loads the app:
  - the sidebar panel opens it with the password (in the URL fragment), so it connects with no
    typing at all;
  - any browser with no saved hosts that opens the web UI is redirected to it and only has to
    enter the password (or pick "Skip").

## 1.0.1

### Fixed
- Paseo terminals and agent shells ran under `/bin/sh` (dash) because `SHELL` was unset;
  it is now `/bin/bash`.

## 1.0.0

### Added
- Initial release, built on the official `ghcr.io/getpaseo/paseo:0.9.2` image (daemon + bundled
  web UI) with the `claude`, `codex` and `opencode` CLIs installed.
- Password protection on by default: an empty `password` option generates a random password on
  first start and writes it back to the add-on's own options via the Supervisor API.
- Sidebar panel (ingress) that frames `external_url`, since Paseo's web app cannot run under
  the ingress path prefix.
- Persistent `/data/home` for Paseo state and agent logins; `/share/paseo` workspace.
- Pinned agent CLIs (claude-code 2.1.281, codex 0.156.1, opencode 1.18.32); `SUPERVISOR_TOKEN` is
  removed from the environment agents inherit.
- Optional `claude_code_oauth_token`, `anthropic_api_key` and `openai_api_key` options.
- No bashio: the upstream image is Debian-based without it, so `run.sh` uses `jq` and `curl`
  directly (same approach as `rustdesk-web`).
