# Changelog

## 0.1.2

### Fixed
- `external_url` is optional and empty by default, but its `url?` schema rejected the empty default, so
  the options could not be saved in Home Assistant. It is now `str?`.

## 0.1.1

### Fixed
- The sidebar panel now starts before the first build instead of after it. During a 10-20 minute
  build nothing listened on the ingress port, so Home Assistant showed "the app seems to not be
  ready".

### Changed
- While a build runs the panel shows its progress (repo, ref, resolved commit, start time and the
  last lines of the build log) and refreshes itself every 5 seconds. `status.json` gained
  `requested.commit` and `requested.startedAt`.
- With `external_url` set, the panel frames the web UI only once the daemon answers; until then it
  says so instead of showing a broken frame.

## 0.1.0

### Added
- First release: a second Paseo add-on (`paseo_dev`, "Paseo Dev") that builds the daemon and web UI
  from a git ref of your own fork instead of installing the npm release, so new features and
  experimental branches can be tried without touching the production Paseo add-on.
- `repo` (default `https://github.com/mattbsea/paseo`) and `ref` (branch, tag or full commit SHA,
  default `main`) options. The ref is fetched one commit deep and built with upstream's own recipe
  (`npm ci`, `build:server`, `build:daemon-web-ui`) as the `paseo` user, into `/data/paseo-dev`.
  A restart rebuilds only when the ref now points at a commit with no finished build; `rebuild_on_start`
  forces one. The current and the previous build are kept.
- The fork's install and build run as `paseo` with a clean environment and a scratch home (no API keys, no
  Supervisor token, no agent logins), after a free-space check; `repo` URLs with credentials are refused.
- A failed fetch or build is reported in the log and the sidebar panel and keeps the previous good
  build running; with none, the add-on stops with the reason.
- The log prints the repo, ref and resolved commit SHA on every start; the sidebar panel shows the
  same plus the build state, Paseo version and last build error (also as JSON at `status.json`
  next to the panel, and in `/data/paseo-dev/status.json`).
- Runs next to the production add-on: own slug, panel ("Paseo Dev", flask icon), host port 6768,
  own `/data` (home, Paseo state, agent logins), own generated password and own workspace
  (`/data/workspace`). Nothing of the production add-on is mapped, and there is no `/share` mapping.
- Same tooling as the production Paseo add-on, copied from it: Claude Code, Codex, OpenCode, Grok and
  agy installed on start, `env_vars`, `apt_packages`, `gh`, `uv`, `bun`, FFmpeg, passwordless sudo for
  agents, and the setup page that connects a browser to the daemon without typing the host.
- `boot: manual`, so the dev add-on never starts by itself after a reboot.
