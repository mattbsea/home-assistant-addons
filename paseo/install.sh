#!/usr/bin/env bash
# Install or update the Paseo daemon and the agent CLIs on every start.
#
# Neither is part of the image, so the add-on version in config.yaml only has to change for changes
# to the add-on itself (extra tools, the ingress wrapper, this script) and not for every upstream
# Paseo release: `paseo_version` picks the daemon version, and `auto_update` decides whether the
# dist-tags are resolved again on each start. Upgrading is then an option change in the
# Configuration tab plus a restart.
#
# The daemon is installed with npm's global layout (lib/node_modules, bin) into a per-version
# directory under /data, so it survives add-on updates and older versions stay available to roll
# back to. /etc/paseo-server-entry points upstream's own entrypoint at the installed one, so
# starting the daemon is unchanged.
#
# Claude Code, Codex and OpenCode go into the persistent home's npm prefix, which run.sh has already
# put on PATH for the daemon, agents and terminals. Grok is the same kind of install (latest on
# start, kept when auto_update is off, failure is not fatal) but its official installer writes
# ~/.grok/bin/grok and leaves the rest of ~/.grok, including the login, in place. agy (Google's
# Antigravity CLI) is installed with Google's own installer too, into ~/.local/bin/agy; see ensure_agy.
#
# Runs as root, from run.sh, before the daemon starts. It never runs anything as `paseo`.
set -euo pipefail
umask 022

APP_ROOT="${PASEO_APP_ROOT:-/data/paseo-app}"
WEB_ASSETS="${PASEO_WEB_ASSETS:-/opt/paseo-addon/web}"
# Upstream's image installs the daemon globally and points /etc/paseo-server-entry at it, so the
# daemon and CLI keep the npm layout (lib/node_modules, bin) here too. npm decides on its own where
# @getpaseo/server lands -- hoisted, or nested under @getpaseo/cli -- so its directory is looked up
# per install and remembered in .entry next to the version marker.
#
# PASEO_APP_ROOT, PASEO_WEB_ASSETS and PASEO_SERVER_ENTRY_FILE can move the three paths off their
# defaults, so a run outside the container (as a normal user, for tests) does not need /opt or
# /etc. run.sh does not set them.
SERVER_ENTRY_FILE="${PASEO_SERVER_ENTRY_FILE:-/etc/paseo-server-entry}"
DAEMON_PACKAGE="@getpaseo/cli"
SERVER_PACKAGE_DIR="@getpaseo/server"
SERVER_ENTRY_REL="dist/scripts/supervisor-entrypoint.js"
AGENT_CLIS=( "@anthropic-ai/claude-code" "@openai/codex" "opencode-ai" )
# https://docs.x.ai/build/overview — `curl -fsSL https://x.ai/cli/install.sh | bash`.
# `stable` is the channel pointer (a version, plain text). Linux builds exist for x86_64 and
# aarch64, which are this add-on's architectures; anything else is skipped. Overridable so the
# tests can point at a fake channel file and a fake installer.
GROK_INSTALL_URL="${GROK_INSTALL_URL:-https://x.ai/cli/install.sh}"
GROK_CHANNEL_URL="${GROK_CHANNEL_URL:-https://x.ai/cli/stable}"
# https://antigravity.google/cli/install.sh is Google's installer for the Antigravity CLI (`agy`). The
# manifest it reads (<base>/manifests/<platform>.json, with "version", "url" and "sha512") is how the
# latest version is looked up here. Linux builds exist for amd64 and arm64; this image is glibc
# (Debian), so no musl platform. Overridable so the tests can use a fake manifest and installer.
AGY_INSTALL_URL="${AGY_INSTALL_URL:-https://antigravity.google/cli/install.sh}"
AGY_MANIFEST_BASE_URL="${AGY_MANIFEST_BASE_URL:-https://antigravity-cli-auto-updater-974169037036.us-central1.run.app}"

REQUESTED_VERSION="${1:-latest}"
case "${2:-true}" in
    true | 1 | yes | on) AUTO_UPDATE=1 ;;
    *) AUTO_UPDATE=0 ;;
esac

log() {
    echo "[paseo-addon] $*"
}

# npm's global layout puts the agent CLIs in the home directory so they persist; fall back to the
# same place run.sh uses if it did not export one.
export NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX:-${HOME}/.npm-global}"
export PATH="${NPM_CONFIG_PREFIX}/bin:${PATH}"

# npm's download cache would otherwise land in ${HOME}/.npm: hundreds of MB that end up in every
# backup, owned by root inside the `paseo` home. Nothing here reuses it, so it lives in a temporary
# directory that goes away with this script.
NPM_CONFIG_CACHE="$(mktemp -d)"
export NPM_CONFIG_CACHE
trap 'rm -rf "${NPM_CONFIG_CACHE}"' EXIT

# A version ends up as a directory name and as part of an npm spec, so it is checked before it is
# used as either: only what semver and npm dist-tags can hold, never empty, never a flag, never a
# path. That also keeps an unusable version from turning `rm -rf "${target}"` into a mistake.
valid_version() {
    case "$1" in
        '' | . | .. | -* | */* | *[!0-9A-Za-z.+_-]*) return 1 ;;
    esac
}

# Echo the concrete version an npm spec resolves to, or fail if there is none. Used for dist-tags
# (`latest`, `beta`) and for the exact versions a user may pin; every version that reaches a path
# has been through here, so it is always a plain version number.
resolve_version() {
    local resolved
    resolved="$(npm view "$1" version 2>/dev/null | tr -d '\r' | tail -n 1)" || return 1
    [[ "${resolved}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]] || return 1
    printf '%s' "${resolved}"
}

# Version of the daemon the `current` symlink points at, if any.
installed_version() {
    [ -f "${APP_ROOT}/current/.installed" ] || return 1
    cat "${APP_ROOT}/current/.installed"
}

# The version to run. A dist-tag with auto_update off keeps whatever is already installed, so
# "latest" means "the latest when it was installed".
desired_version() {
    local requested="$1" installed
    if [[ ! "${requested}" =~ ^[0-9] ]] && [ "${AUTO_UPDATE}" != "1" ]; then
        if installed="$(installed_version)"; then
            printf '%s' "${installed}"
            return 0
        fi
    fi
    resolve_version "${DAEMON_PACKAGE}@${requested}"
}

# One "npm ls -g" for the npm agent CLIs, as "<package> <version or empty>" lines.
installed_agent_clis() {
    npm ls -g --depth=0 --json 2>/dev/null | node -e '
        let raw = "";
        process.stdin.on("data", (chunk) => (raw += chunk)).on("end", () => {
            let tree = {};
            try { tree = JSON.parse(raw); } catch {}
            const deps = tree.dependencies || {};
            for (const name of process.argv.slice(1)) {
                const entry = deps[name];
                process.stdout.write(`${name} ${(entry && entry.version) || ""}\n`);
            }
        });
    ' "${AGENT_CLIS[@]}" || true
}

# The agent CLIs follow auto_update as well, but are always installed when missing.
ensure_agent_clis() {
    local package installed wanted changed=0
    while read -r package installed; do
        [ -n "${package}" ] || continue
        if [ -n "${installed}" ] && [ "${AUTO_UPDATE}" != "1" ]; then
            continue
        fi
        if ! wanted="$(resolve_version "${package}")"; then
            log "WARNING: could not resolve ${package} on npm; leaving ${installed:-nothing} installed."
            continue
        fi
        [ "${installed}" = "${wanted}" ] && continue
        log "Installing ${package}@${wanted} (installed: ${installed:-none})."
        if npm install -g --no-audit --no-fund --loglevel=warn "${package}@${wanted}" </dev/null; then
            changed=1
        else
            log "WARNING: could not install ${package}@${wanted}; keeping ${installed:-none}."
        fi
    done < <(installed_agent_clis)
    if [ "${changed}" = "1" ]; then
        # Installed as root, but the daemon and agents run as `paseo` and should be able to add
        # global packages of their own.
        chown -R paseo:paseo "${NPM_CONFIG_PREFIX}"
    fi
}

# Version of the Grok binary in the persistent home, if it runs. `grok --version` prints
# "grok 1.0.92 (commit) [stable]". The probe must not start Grok's own updater.
installed_grok_version() {
    local bin="${HOME}/.grok/bin/grok" line status=0
    [ -x "${bin}" ] || return 1
    if command -v timeout >/dev/null 2>&1; then
        line="$(GROK_DISABLE_AUTOUPDATER=1 timeout 30 "${bin}" --version </dev/null 2>/dev/null)" || status=$?
    else
        line="$(GROK_DISABLE_AUTOUPDATER=1 "${bin}" --version </dev/null 2>/dev/null)" || status=$?
    fi
    [ "${status}" -eq 0 ] || return 1
    line="${line%%$'\n'*}"
    [[ "${line}" =~ ([0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._]+)?) ]] || return 1
    printf '%s' "${BASH_REMATCH[1]}"
}

# The channel pointer is the latest stable version. Same shape the installer accepts as its argument.
resolve_grok_version() {
    local resolved
    resolved="$(curl -fsSL "${GROK_CHANNEL_URL}" | tr -d '[:space:]')" || return 1
    [[ "${resolved}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._]+)?$ ]] || return 1
    printf '%s' "${resolved}"
}

# The published installer. It downloads the release for this machine, refuses to replace the
# current binary unless the download runs `grok --version`, and does not remove ~/.grok/auth.json.
# No checksum sidecar is published for these artifacts (the .sha256 URLs 404); that smoke test is
# the check the installer itself ships with. GROK_INSTALL_SH replaces the download in tests.
install_grok() {
    local version="$1"
    if [ -n "${GROK_INSTALL_SH:-}" ]; then
        bash "${GROK_INSTALL_SH}" "${version}"
        return
    fi
    curl -fsSL "${GROK_INSTALL_URL}" | bash -s "${version}"
}

# The installer runs as root and rewrites a few paths under the persistent home (the new binary,
# ~/.grok/config.toml, ~/.bashrc). Hand those back to `paseo`. Not the whole ~/.grok tree: sessions
# and the login are not touched here, and a recursive chown would dirty every backup.
give_grok_to_paseo() {
    local path
    [ "$(id -u)" -eq 0 ] || return 0
    id paseo >/dev/null 2>&1 || return 0
    if [ -d "${HOME}/.grok" ]; then
        chown paseo:paseo "${HOME}/.grok" \
            || log "WARNING: could not give ${HOME}/.grok to the paseo user."
    fi
    for path in "${HOME}/.grok/bin" "${HOME}/.grok/downloads" "${HOME}/.grok/completions" \
        "${HOME}/.grok/docs"; do
        if [ -d "${path}" ]; then
            chown -R paseo:paseo "${path}" \
                || log "WARNING: could not give ${path} to the paseo user."
        fi
    done
    # Directories the installer may have created as root (fish completions). The directory only,
    # so files the user already had in there keep their owner.
    for path in "${HOME}/.config/fish" "${HOME}/.config/fish/completions"; do
        if [ -d "${path}" ]; then
            chown paseo:paseo "${path}" \
                || log "WARNING: could not give ${path} to the paseo user."
        fi
    done
    for path in "${HOME}/.grok/config.toml" "${HOME}/.grok/managed_config.toml" \
        "${HOME}/.grok/requirements.toml" "${HOME}/.bashrc" \
        "${HOME}/.local/bin/grok" "${HOME}/.local/bin/agent" \
        "${HOME}/.config/fish/completions/grok.fish"; do
        if [ -e "${path}" ] || [ -L "${path}" ]; then
            chown -h paseo:paseo "${path}" \
                || log "WARNING: could not give ${path} to the paseo user."
        fi
    done
}

# Install or update Grok. Same rules as the npm CLIs: missing is always installed, auto_update off
# keeps whatever is there, and a failure is logged without stopping the daemon install. An
# architecture with no published build is skipped.
ensure_grok() {
    local machine arch="" installed wanted
    machine="${GROK_UNAME_M:-$(uname -m)}"
    case "${machine}" in
        x86_64|amd64|AMD64) arch="x86_64" ;;
        arm64|aarch64|ARM64) arch="aarch64" ;;
        *)
            log "Grok has no build for ${machine}; skipping."
            return 0
            ;;
    esac
    installed="$(installed_grok_version || true)"
    if [ -n "${installed}" ] && [ "${AUTO_UPDATE}" != "1" ]; then
        return 0
    fi
    if ! wanted="$(resolve_grok_version)"; then
        log "WARNING: could not resolve the latest Grok version; leaving ${installed:-nothing} installed."
        return 0
    fi
    [ "${installed}" = "${wanted}" ] && return 0
    log "Installing Grok ${wanted} (${arch}, installed: ${installed:-none})."
    if install_grok "${wanted}"; then
        give_grok_to_paseo
    else
        give_grok_to_paseo
        log "WARNING: could not install Grok ${wanted}; keeping ${installed:-none}."
    fi
    return 0
}

# Run a command with HOME and the XDG directories pointed at a throwaway directory, so agy and its
# installer cannot read or write ~/.gemini, ~/.config or anything else in the persistent home.
with_throwaway_home() {
    local dir="$1"
    shift
    env HOME="${dir}" XDG_CONFIG_HOME="${dir}/.config" XDG_DATA_HOME="${dir}/.local/share" \
        XDG_STATE_HOME="${dir}/.local/state" XDG_CACHE_HOME="${dir}/.cache" "$@"
}

# Version of ~/.local/bin/agy, if it runs. `agy --version` prints just "1.5.31". It runs in a
# throwaway home with no stdin, so the probe cannot read ~/.gemini or ask anything.
installed_agy_version() {
    local bin="${HOME}/.local/bin/agy" line status=0 probe_home
    [ -x "${bin}" ] || return 1
    probe_home="$(mktemp -d)" || return 1
    if command -v timeout >/dev/null 2>&1; then
        line="$(with_throwaway_home "${probe_home}" timeout 30 "${bin}" --version </dev/null 2>/dev/null)" || status=$?
    else
        line="$(with_throwaway_home "${probe_home}" "${bin}" --version </dev/null 2>/dev/null)" || status=$?
    fi
    rm -rf "${probe_home}"
    [ "${status}" -eq 0 ] || return 1
    line="${line%%$'\n'*}"
    [[ "${line}" =~ ([0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._]+)?) ]] || return 1
    printf '%s' "${BASH_REMATCH[1]}"
}

# The release manifest for this platform names the latest version.
resolve_agy_version() {
    local manifest resolved
    manifest="$(curl -fsSL "${AGY_MANIFEST_BASE_URL}/manifests/linux_${1}.json")" || return 1
    resolved="$(printf '%s\n' "${manifest}" \
        | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    [[ "${resolved}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9._]+)?$ ]] || return 1
    printf '%s' "${resolved}"
}

# Google's installer downloads the release, checks its sha512 against the manifest and then runs
# `agy install`, which edits shell profiles. It runs from a file (not a pipe, which </dev/null would
# replace) in a throwaway home with --dir, so the real ~/.bashrc and ~/.gemini are never touched, and
# the binary only replaces ~/.local/bin/agy once the whole install succeeded. The new binary is
# copied to a fresh temporary file next to its target and renamed over it, so a symlink planted at
# the target is replaced, not followed.
install_agy() {
    local stage bin="${HOME}/.local/bin" tmp=""
    stage="$(mktemp -d)" || return 1
    if ! mkdir -p "${stage}/home" "${stage}/bin" \
        || ! curl -fsSL -o "${stage}/install.sh" "${AGY_INSTALL_URL}" \
        || ! with_throwaway_home "${stage}/home" bash "${stage}/install.sh" --dir "${stage}/bin" </dev/null \
        || [ ! -x "${stage}/bin/agy" ] \
        || ! mkdir -p "${bin}" \
        || ! tmp="$(mktemp "${bin}/.agy.new.XXXXXX")" \
        || ! cp "${stage}/bin/agy" "${tmp}" \
        || ! chmod 755 "${tmp}"; then
        [ -z "${tmp}" ] || rm -f "${tmp}"
        rm -rf "${stage}"
        return 1
    fi
    if [ "$(id -u)" -eq 0 ] && id paseo >/dev/null 2>&1; then
        chown -h paseo:paseo "${tmp}" || log "WARNING: could not give ${bin}/agy to the paseo user."
    fi
    if ! mv -f "${tmp}" "${bin}/agy"; then
        rm -f "${tmp}"
        rm -rf "${stage}"
        return 1
    fi
    rm -rf "${stage}"
}

# Install or update agy. Same rules as Grok: missing is always installed, a failure is logged and
# never stops the daemon install, and an unsupported architecture is skipped. Unlike Grok, an existing
# install is only replaced by a newer manifest version: agy updates itself when it runs, so it can be
# ahead of the manifest, and auto_update off does not pin it. Login and settings (~/.gemini and
# friends) are not touched.
ensure_agy() {
    local machine arch="" installed wanted now
    machine="${AGY_UNAME_M:-$(uname -m)}"
    case "${machine}" in
        x86_64|amd64|AMD64) arch="amd64" ;;
        arm64|aarch64|ARM64) arch="arm64" ;;
        *)
            log "agy has no build for ${machine}; skipping."
            return 0
            ;;
    esac
    installed="$(installed_agy_version || true)"
    if [ -n "${installed}" ] && [ "${AUTO_UPDATE}" != "1" ]; then
        return 0
    fi
    if ! wanted="$(resolve_agy_version "${arch}")"; then
        log "WARNING: could not resolve the latest agy version; leaving ${installed:-nothing} installed."
        return 0
    fi
    if [ -n "${installed}" ]; then
        [ "${installed}" = "${wanted}" ] && return 0
        if [ "$(printf '%s\n%s\n' "${installed}" "${wanted}" | sort -V | head -n 1)" != "${installed}" ]; then
            log "agy ${installed} is newer than the published ${wanted}; leaving it."
            return 0
        fi
    fi
    log "Installing agy ${wanted} (${arch}, installed: ${installed:-none})."
    if install_agy; then
        now="$(installed_agy_version || true)"
        log "agy ${now:-unknown} is installed."
        if [ "${now}" != "${wanted}" ]; then
            log "WARNING: expected agy ${wanted} but found ${now:-nothing}."
        fi
    else
        log "WARNING: could not install agy ${wanted}; keeping ${installed:-none}."
    fi
    return 0
}

# The daemon entry point inside an installed prefix, as a path relative to that prefix. npm decides
# on its own where @getpaseo/server lands -- hoisted, or nested under @getpaseo/cli -- so the file is
# looked up per install and remembered in .entry, and nothing has to search the tree on later starts.
find_server_entry() {
    local prefix="$1" found
    found="$(find "${prefix}/lib/node_modules" -type f \
        -path "*/${SERVER_PACKAGE_DIR}/${SERVER_ENTRY_REL}" -print -quit 2>/dev/null)" || return 1
    [ -n "${found}" ] || return 1
    printf '%s' "${found#"${prefix}"/}"
}

server_entry() {
    local prefix="$1" relative
    relative="$(cat "${prefix}/.entry" 2>/dev/null || true)"
    if [ -z "${relative}" ]; then
        relative="$(find_server_entry "${prefix}")" || return 1
        printf '%s\n' "${relative}" > "${prefix}/.entry"
    fi
    printf '%s' "${prefix}/${relative}"
}

# Make the bundled web UI configure itself for this add-on's daemon: add the setup page next to the
# app and a small redirect to it (only when the browser has no saved hosts) at the top of <head>.
# This ran while the image was built; the web UI now arrives with every installed version, so it
# runs per version here, and again on each start so that a changed page reaches installed versions.
patch_web_ui() {
    local server_dir="$1" web_ui="${1}/dist/server/web-ui" snippet
    if [ ! -f "${web_ui}/index.html" ]; then
        log "WARNING: ${web_ui}/index.html is missing; the setup page and redirect were not added."
        return 0
    fi
    cp "${WEB_ASSETS}/paseo-setup.html" "${web_ui}/paseo-setup.html"
    # The daemon serves the pre-compressed copies when they are there, which would be the unpatched
    # originals.
    rm -f "${web_ui}/paseo-setup.html.gz" "${web_ui}/paseo-setup.html.br" \
          "${web_ui}/index.html.gz" "${web_ui}/index.html.br"
    snippet="$(tr -d '\n' < "${WEB_ASSETS}/index-redirect.html")"
    if grep -qF "${snippet}" "${web_ui}/index.html"; then
        return 0
    fi
    if ! SNIPPET="${snippet}" node -e '
        const fs = require("fs");
        const head = fs.readFileSync(process.argv[1], "utf8");
        if (!/<head>/i.test(head)) process.exit(1);
        fs.writeFileSync(process.argv[1], head.replace(/<head>/i, (m) => m + process.env.SNIPPET));
    ' "${web_ui}/index.html"; then
        log "WARNING: no <head> in ${web_ui}/index.html; skipping the setup redirect."
    fi
    grep -q 'paseo-setup.html' "${web_ui}/index.html" \
        || log "WARNING: the setup page link is missing from ${web_ui}/index.html."
}

# Install one version into its own directory and make it current. Building it under a temporary name
# and moving it into place keeps a half-installed version from ever being picked up.
install_daemon() {
    local version="$1"
    local target="${APP_ROOT}/${version}" tmp entry entry_rel
    if ! valid_version "${version}"; then
        log "ERROR: '${version}' is not a usable Paseo version."
        return 1
    fi
    if [ -f "${target}/.installed" ]; then
        log "Paseo ${version} is already installed."
    else
        tmp="${APP_ROOT}/.tmp-${version}.$$"
        rm -rf "${tmp}"
        mkdir -p "${tmp}"
        log "Installing Paseo ${version} (npm downloads about 500 MB; a few minutes)."
        if ! npm install -g --prefix "${tmp}" --no-audit --no-fund --loglevel=warn \
                "${DAEMON_PACKAGE}@${version}"; then
            log "ERROR: could not install ${DAEMON_PACKAGE}@${version}."
            rm -rf "${tmp}"
            return 1
        fi
        if ! entry_rel="$(find_server_entry "${tmp}")"; then
            log "ERROR: ${DAEMON_PACKAGE}@${version} came without ${SERVER_PACKAGE_DIR}/${SERVER_ENTRY_REL}."
            rm -rf "${tmp}"
            return 1
        fi
        printf '%s\n' "${entry_rel}" > "${tmp}/.entry"
        printf '%s\n' "${version}" > "${tmp}/.installed"
        rm -rf "${target:?}"
        mv "${tmp}" "${target}"
    fi
    if ! entry="$(server_entry "${target}")" || [ ! -f "${entry}" ] || ! node --check "${entry}"; then
        log "ERROR: Paseo ${version} has no usable daemon entry point."
        return 1
    fi
    if [ -d "${APP_ROOT}/current" ] && [ ! -L "${APP_ROOT}/current" ]; then
        rm -rf "${APP_ROOT:?}/current"
    fi
    ln -sfn "${target}" "${APP_ROOT}/current"
    patch_web_ui "${entry%"${SERVER_ENTRY_REL}"}"
    printf '%s\n' "${APP_ROOT}/current/${entry#"${target}"/}" > "${SERVER_ENTRY_FILE}"
    node --check "${APP_ROOT}/current/${entry#"${target}"/}"
}

# Keep the current version and the newest other one, so a rollback target survives an upgrade.
prune_versions() {
    local current other name
    current="$(installed_version || true)"
    [ -n "${current}" ] || return 0
    other=""
    while read -r name; do
        [ "${name}" = "${current}" ] || other="${name}"
    done < <(find "${APP_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -printf '%f\n' | sort -V)
    while read -r name; do
        if [ "${name}" != "${current}" ] && [ "${name}" != "${other}" ]; then
            log "Removing the older Paseo ${name} install."
            rm -rf "${APP_ROOT:?}/${name}"
        fi
    done < <(find "${APP_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -printf '%f\n')
    if [ -d "${APP_ROOT}" ]; then
        find "${APP_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '.tmp-*' -exec rm -rf {} +
    fi
}

main() {
    mkdir -p "${APP_ROOT}"
    ensure_agent_clis
    # A Grok failure must not stop the daemon install. ensure_grok already logs and returns 0; this
    # catches anything it did not.
    ensure_grok || log "WARNING: Grok install step failed; continuing."
    ensure_agy || log "WARNING: agy install step failed; continuing."

    local version installed
    if ! version="$(desired_version "${REQUESTED_VERSION}")"; then
        version=""
        if installed="$(installed_version)"; then
            log "WARNING: could not resolve '${REQUESTED_VERSION}' as a ${DAEMON_PACKAGE} version or dist-tag; staying on ${installed}."
            version="${installed}"
        else
            log "ERROR: '${REQUESTED_VERSION}' is not a ${DAEMON_PACKAGE} version or dist-tag, and there is nothing installed to fall back to."
            exit 1
        fi
    fi
    if ! install_daemon "${version}"; then
        if [ "${version}" != "$(installed_version || true)" ] && installed="$(installed_version)"; then
            log "WARNING: falling back to the installed Paseo ${installed}."
            install_daemon "${installed}" || exit 1
        else
            exit 1
        fi
    fi
    prune_versions
    log "Paseo $(installed_version) is ready (${APP_ROOT}/current)."
}

# PASEO_INSTALL_ONLY=grok or =agy runs just that step, so tests do not download Paseo. Unset in the add-on.
case "${PASEO_INSTALL_ONLY:-}" in
    grok) ensure_grok ;;
    agy) ensure_agy ;;
    *) main ;;
esac
