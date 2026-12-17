# Paseo Dev

A second copy of the [Paseo](https://paseo.sh) add-on for **testing your own fork**: instead of the
npm release it builds the Paseo daemon and web UI from a git ref (branch, tag or commit) of
`https://github.com/mattbsea/paseo` and runs that, next to the production **Paseo** add-on. Use it
to try an experimental branch such as `fm/paseo-upload-limit` on your phone and in the browser before
it goes anywhere near production.

Everything else matches the production add-on (the agent CLIs `claude`, `codex`, `opencode`, `grok`
and `agy`, `gh`, `uv`, `bun`, FFmpeg, `env_vars`, `apt_packages`, password handling), so a branch is
tested in the same environment it will run in. See the production add-on's documentation for those
parts; this page covers what is different.

> **Security: this add-on runs whatever code is on the chosen ref, with the add-on's permissions.**
> A build runs the fork's `npm ci` (dependency install scripts), the build and then the daemon, and
> agents get passwordless `sudo` (root inside the container) and the add-on's environment, including
> the password and API keys you set. Only point `repo` and `ref` at code from your own fork that
> you have looked at. Do not put a ref from somebody else's repository, or an unreviewed pull
> request, here. The install and build steps run as the unprivileged `paseo` user with a clean
> environment (no API keys, no Supervisor token, and a scratch home instead of `/data/home`), but the
> daemon you then start has the same access as in the production add-on.

## Testing a branch, step by step

1. Push the branch to your fork (for example `fm/paseo-upload-limit` to `mattbsea/paseo`).
2. **Settings → Add-ons → Paseo Dev → Configuration**: set `ref` to the branch name. Leave `repo` as it
   is. Save.
3. **Start** (or **Restart**) the add-on and open the **Log** tab. The first start shows:

   ```
   [paseo-dev] repo option: https://github.com/mattbsea/paseo
   [paseo-dev] ref option:  fm/paseo-upload-limit
   [paseo-dev] Resolved:   2082802ce99690ed1fafa5dcc05ab45decfad1bb
   [paseo-dev] Building https://github.com/mattbsea/paseo @ fm/paseo-upload-limit (...)
   ...
   [paseo-dev] Ready: https://github.com/mattbsea/paseo @ fm/paseo-upload-limit = 2082802c...
   [paseo-dev] running commit: 2082802c... (state: ok)
   ```

   **The first build takes 10-20 minutes** (about 2 GB of npm packages; a Raspberry Pi class host
   can take longer). It compiles the whole monorepo including the Expo web app, so it needs about
   **6 GB of free storage while building** (about 1 GB is kept per finished build) and **several GB of
   free memory** (the web export peaked at about 5 GB). Keep **Log** open; nothing answers on port 6768
   until it says `Ready`. The sidebar panel is up right away and shows the build progress.
4. Open the **Paseo Dev** entry in the sidebar. It opens straight away, also during the first build (where it shows the progress and refreshes
   itself), then shows the repo, ref and commit that are running, and links to the daemon. Or browse to `http://<home-assistant-ip>:6768` and enter the password.
5. Test the feature (in the browser and in the iPhone app, below).
6. Push more commits to the same branch and **Restart**: the ref now points at a new commit, so it is
   fetched and rebuilt (usually faster than the first build). Restarting without new commits
   reuses the finished build and starts in seconds.
7. To test another branch, change `ref` and restart. The current and the previous build are kept, so
   switching back to the previous ref does not rebuild.
8. If a build looks wrong (for example after changing the add-on, or to rule out a stale build) turn
   `rebuild_on_start` on for one restart, then turn it off again.

When a build fails, the log says why (`ERROR: the build of <sha> failed`, with the build output above it
and in `/data/paseo-dev/last-build.log`) and the previous good build keeps running; the sidebar
panel shows the failure. Only if there is no earlier build does the add-on stop, with
`ERROR: there is no Paseo build to start`.

`ref` can be a branch, a tag or a **full** 40-character commit SHA; an abbreviated SHA is not
accepted by `git fetch`. `repo` must be an `https://` URL of a public repository, without credentials in it (private
repositories are not supported: the build has no credentials). The add-on needs about 8 GB of free
storage to start a build and says so in the log when it does not have it.

## What is running

- **Log**: every start prints the repo, ref and resolved commit SHA (`repo option`, `ref option`,
  `running repo`, `running ref`, `running commit`).
- **Sidebar panel**: a status block with state (`ok`, `building`, `failed`), repo, ref, the commit
  (linked to GitHub), the Paseo version in that commit's `package.json`, when it was built and the last
  build error. The panel's `status.json` serves the same as JSON.
- **File**: `/data/paseo-dev/status.json` inside the add-on.

Note that the daemon's own `/api/health` and `/api/status` answer with a status and the version in
`package.json`, which a branch often does not change. The commit is the one from the log and the panel.

## iPhone app

The production add-on stays as it is; add the dev add-on as a **second host**:

1. In the Paseo app, **Settings → Add host → Direct connection**.
2. Host: your Home Assistant's address, port **6768**. Over your LAN or VPN that is
   `<home-assistant-ip>` with **Use SSL off**. To reach it from outside, put it behind an HTTPS
   reverse proxy (below) and use that host name, port 443, **Use SSL** on.
3. Password: the one in **Paseo Dev → Configuration** (generated on first start).
4. Give the host a name such as "Paseo Dev" so the two are easy to tell apart.

The production host (port 6767, `paseo.example.com`) is untouched and keeps working at the same time.

## Reverse proxy (optional)

Reachable over HTTP on the LAN is enough to test. For HTTPS, create a second **Proxy Host** in
Nginx Proxy Manager with the same settings as for the production add-on (Websockets Support on, SSL
with **Force SSL**, the same custom Nginx block) pointing at the Home Assistant host, port **6768**,
on a different domain such as `paseo-dev.example.com`. Then set `external_url` to
`https://paseo-dev.example.com` and add that name to `hostnames`. The sidebar panel then also frames it (once the daemon is up).

## Options

| Option | Default | Description |
| --- | --- | --- |
| `repo` | `https://github.com/mattbsea/paseo` | `https://` URL of the repository to build. |
| `ref` | `main` | Branch, tag or full commit SHA to build and run. |
| `rebuild_on_start` | `false` | Rebuild on the next start even when the ref's commit is already built. Turn off afterwards. |
| `auto_update` | `true` | Move Claude Code, Codex, OpenCode, Grok and agy to their newest releases on each start (agy also updates itself). |
| `password` | *(generated)* | Password for all clients. Empty = generate one on first start and save it here. |
| `external_url` | *(empty)* | Optional HTTPS address of the daemon; when set, the sidebar panel frames it. |
| `hostnames` | `[]` | Extra `Host` headers the daemon accepts (for a reverse proxy name). IPs and `localhost` always work. |
| `trusted_proxies` | `loopback, 172.30.32.0/23` | Proxies whose `X-Forwarded-*` headers are trusted. |
| `workspace_dir` | `/data/workspace` | Directory the daemon starts in. |
| `claude_code_oauth_token`, `anthropic_api_key`, `openai_api_key` | | Optional agent credentials, as in the production add-on. |
| `env_vars` | `[]` | Extra environment variables for the daemon, agents and terminals. `PASEO_DEV_ROOT` is reserved as well as the production add-on's reserved names. |
| `apt_packages` | `[]` | Debian packages installed with `apt-get` on every start. |

## How it stays separate from the production add-on

| | Paseo (production) | Paseo Dev |
| --- | --- | --- |
| Slug / name | `paseo` / Paseo | `paseo_dev` / Paseo Dev |
| Host port | 6767 | **6768** |
| Sidebar | Paseo, robot icon | Paseo Dev, flask icon |
| Daemon | npm release (`paseo_version`) | built from `repo` + `ref` |
| Storage | its own `/data` | its own `/data` (Home Assistant gives each add-on a private one) |
| Password | own, generated into its options | own, generated into its options |
| Workspace | `/share/paseo` | `/data/workspace` |
| `/share` | mapped read-write | **not mapped** |
| Starts at boot | yes | no (`boot: manual`) |

The production add-on maps `/share` so repositories in `/share/paseo` are visible to other add-ons.
The dev add-on has no such need: its workspace is inside its own storage, so a branch under test
cannot read or write the production workspace or anything else in `/share`. Because the two add-ons
have separate `/data`, the dev add-on has its own agent logins: log in to the agents you want to
use once from a Paseo terminal (see the production add-on's documentation), or set the credential
options.

Both add-ons can run at once, but each runs agents, so mind the memory of the host.

## Storage

- `/data/paseo-dev` — the git cache, the current and previous build (each reduced to the files the
  daemon loads, about 150 MB; the temporary full build tree needs about 6 GB), `status.json` and
  `last-build.log`. Excluded from backups (`backup_exclude`): it is rebuilt from the ref on start, so
  the first start after restoring a backup or reinstalling builds again (10-20 minutes).
- `/data/home` — Paseo state (`.paseo`), agent logins and config, the agent CLIs, caches. Included
  in backups; treat them as sensitive.
- `/data/workspace` — the default workspace.

## Limits

- Only the build recipe in upstream's `docker/base/Dockerfile` is used (`npm ci`, `npm run build:server`,
  `npm run build:daemon-web-ui`). A ref that changes how Paseo is built needs an update of
  `build-fork.sh` in this add-on.
- amd64 and aarch64 only, like the production add-on. A build of the same commit is not shared
  between architectures.
- Provider CLIs are installed on start exactly as in the production add-on; there is no separate
  version pin for them.
