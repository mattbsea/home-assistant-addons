# Claude Terminal for Home Assistant

This repository contains a custom add-on that integrates Anthropic's Claude Code CLI with Home Assistant.

## Installation

To add this repository to your Home Assistant instance:

1. Go to **Settings** → **Add-ons** → **Add-on Store**
2. Click the three dots menu in the top right corner
3. Select **Repositories**
4. Add the URL: `https://github.com/heytcass/home-assistant-addons`
5. Click **Add**

## Add-ons

### Claude Terminal

A web-based terminal interface with Claude Code CLI pre-installed. This add-on provides a terminal environment directly in your Home Assistant dashboard, allowing you to use Claude's powerful AI capabilities for coding, automation, and configuration tasks.

Features:
- Web terminal access through your Home Assistant UI
- Pre-installed Claude Code CLI that launches automatically
- Direct access to your Home Assistant config directory
- No configuration needed (uses OAuth)
- Access to Claude's complete capabilities including:
  - Code generation and explanation
  - Debugging assistance
  - Home Assistant automation help
  - Learning resources

[Documentation](claude-terminal/DOCS.md)

### Personal AI Infrastructure (PAI)

A Home Assistant add-on for [Daniel Miessler's Personal AI Infrastructure](https://github.com/danielmiessler/Personal_AI_Infrastructure). It clones the PAI repository, installs it, and runs it as a single sidebar panel.

Features:
- One **PAI** sidebar panel with **Pulse** and **Claude Code** tabs
- *PAI Observatory* dashboard, automatically rebuilt to work behind the ingress proxy
- Claude Code web terminal for PAI setup (e.g. the `/interview` wizard)
- One-click setup — no manual install or shell work
- Persistent storage of the PAI repository and state in `/data`
- Optional ElevenLabs voice support

[Documentation](pai/DOCS.md)

### Tesla Fleet Telemetry

Self-hosted [Tesla fleet-telemetry](https://github.com/teslamotors/fleet-telemetry) server. Tesla vehicles stream high-frequency telemetry directly to your Home Assistant host over an encrypted, mutually-authenticated WebSocket, and the server fans those records out to your chosen backends.

Features:
- Runs the official `fleet-telemetry` binary, all server settings exposed on the Configuration page
- First-class backends: Logger (stdout), MQTT (auto-discovers the HA Mosquitto broker), and Google Pub/Sub
- Raw-JSON escape hatch for advanced backends (Kafka, Kinesis, ZMQ)
- mTLS handled by the add-on, with automatic certificate fetch/renew from NGINX Proxy Manager
- Bring-your-own reverse proxy (a TCP passthrough Stream) for public exposure

[Documentation](fleet-telemetry/DOCS.md)

### RustDesk Server

Self-hosted [RustDesk](https://rustdesk.com) relay server (`hbbs`/`hbbr`), headless — no GUI,
no browser client of its own. Pair with **RustDesk Web Client** below for browser access.

Features:
- Runs the official `rustdesk-server` `hbbs`/`hbbr` binaries, each independently auto-restarted on crash
- Persistent server identity keypair across restarts and updates
- Optional pre-shared key or encrypted-only enforcement

[Documentation](rustdesk-server/DOCS.md)

### OmniRoute

Free AI gateway — 268+ providers, one OpenAI-compatible endpoint, auto-fallback. Pools documented free tiers from 90+ providers into ~1.6B free tokens/month. RTK+Caveman compression saves 15–95% tokens automatically.

Features:
- OpenAI-compatible API at `/v1` — works with Claude Code, Codex, Cursor, Cline, Copilot
- 4-tier auto-fallback (Subscription → API → Cheap → Free) in milliseconds
- Token compression (RTK + Caveman stacked, 15–95% savings)
- Dashboard with live free-tier quota tracking
- MCP server (104 tools) and A2A protocol support

**Version:** 3.8.48

[Documentation](omniroute/DOCS.md)

### RustDesk Web Client

Browser-accessible RustDesk client — web-admin and web client, served from your Home Assistant
sidebar over ingress. Requires the **RustDesk Server** add-on above.

Features:
- Web-admin (`/_admin/`) for managing users, address books, and share links
- Browser-based remote control of RustDesk peers, no native app install needed (requires a
  one-time reverse-proxy TLS setup — see the Note below)
- Persistent database (users, address book, logs) across restarts and updates

Note: the browser client's remote-control connection needs a reverse proxy TLS setup beyond
ingress — see [Documentation](rustdesk-web/DOCS.md) for the NGINX Proxy Manager steps.

[Documentation](rustdesk-web/DOCS.md)

### Paseo

[Paseo](https://paseo.sh) daemon and web UI — run and supervise Claude Code, Codex, OpenCode, Grok
and agy agents from the Home Assistant sidebar, any browser, or the Paseo iPhone/Android app.

Features:
- Official Paseo daemon with the bundled web UI, plus the `claude`, `codex`, `opencode`, `grok` and `agy` CLIs
- Password protected by default: a random password is generated on first start and saved to the
  add-on's Configuration tab
- Sidebar panel that opens the web UI through your HTTPS reverse proxy
- Agent logins, Paseo state and workspaces persist across restarts and updates

[Documentation](paseo/DOCS.md)

### Paseo Dev

A second Paseo add-on for testing your own fork: it builds the daemon and web UI from a git ref
(branch, tag or commit) of `mattbsea/paseo` instead of installing the npm release, and runs next to
the production Paseo add-on on its own port (6768), password, storage and sidebar entry.

Features:
- `repo` and `ref` options; a restart rebuilds only when the ref points at a new commit, and a failed
  build keeps the previous good one running
- Repo, ref and commit SHA shown in the log and the sidebar panel
- Same agent CLIs and tools as the production Paseo add-on; nothing of it is shared or mapped
- Runs whatever code is on the ref with the add-on's permissions: use refs from your own fork only

[Documentation](paseo-dev/DOCS.md)

### Paseo Hub

[Paseo Hub](https://paseo.sh/docs/hub) — the self-hosted automation layer for Paseo. Triggers from
GitHub, Slack and Discord start agents on your Paseo daemons, with a record of everything that ran.

Features:
- Official `@getpaseo/hub` with an embedded database persisted in `/data` (or PostgreSQL)
- Optional unattended first account, provider apps via `env_vars`
- Served on port 3000 behind your HTTPS reverse proxy; connect daemons with `paseo hub connect`

[Documentation](paseo-hub/DOCS.md)

### Food Tracker (nutrition-mcp)

Self-hosted nutrition tracker in one add-on: a fork of [nutrition-mcp](https://github.com/akutishevsky/nutrition-mcp)
with SQLite storage instead of a cloud database. Log meals by chatting with Claude, sync daily totals with
Apple Health through two iOS Shortcuts, and view a dashboard.

Features:
- MCP server for Claude custom connectors, secured by a secret key in the URL path
- Apple Health Shortcut API with its own separate key
- Password-protected dashboard: calories and macros against goals, trends, meals, water, weight
- Data in `/data` (SQLite), cold backups so the database is always consistent; amd64 and aarch64
- Served on port 18440 behind your HTTPS reverse proxy

[Documentation](food-tracker/DOCS.md)

### Plex Media Server (TV tuner)

The community [Plex app](https://github.com/hassio-addons/app-plex) (MIT, run from its prebuilt image) with the
USB DVB TV tuner (Hauppauge WinTV-dualHD) passed through for Plex Live TV & DVR. Includes a procedure for
moving an existing Plex library over from the upstream app.

[Documentation](plex-dvb/DOCS.md)

## Community Tools

Tools built by the community to enhance Claude Terminal:

- **[ha-ws-client-go](https://github.com/schoolboyqueue/home-assistant-blueprints/tree/main/scripts/ha-ws-client-go)** by [@schoolboyqueue](https://github.com/schoolboyqueue) - Lightweight Go CLI for Home Assistant WebSocket API. Gives Claude direct access to entity states, service calls, automation traces, and real-time monitoring. Single binary, no dependencies.

- **[Claude Home Assistant Plugins](https://github.com/ESJavadex/claude-homeassistant-plugins)** by [@ESJavadex](https://github.com/ESJavadex) - A collection of Claude Code skills/plugins for Home Assistant, including YAML validation, pre-save hooks, and Lovelace dashboard validation.

- **[Claude Terminal Pro](https://github.com/ESJavadex/claude-code-ha)** by [@ESJavadex](https://github.com/ESJavadex) - A fork with additional features including image paste support, persistent package management, and auto-install configuration.

## Support

If you have any questions or issues with this add-on, please create an issue in this repository.

## Credits

This add-on was created with the assistance of Claude Code itself! The development process, debugging, and documentation were all completed using Claude's AI capabilities.

## License

This repository is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
