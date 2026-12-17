#!/usr/bin/env bash
# Install or update the agent CLIs (Claude Code, Codex, OpenCode, Grok, agy) on every start.
#
# Copied from the production paseo add-on's install.sh (add-ons are built independently, so this
# is a copy, not a shared file) with the daemon install removed: the Paseo daemon of this add-on is
# built from a git ref by build-fork.sh. Keep the provider functions in sync with paseo/install.sh.
#
# Claude Code, Codex and OpenCode go into the persistent home's npm prefix, which run.sh has already
# put on PATH for the daemon, agents and terminals. Grok is the same kind of install (latest on
# start, kept when auto_update is off, failure is not fatal) but its official installer writes
# ~/.grok/bin/grok and leaves the rest of ~/.grok, including the login, in place. agy (Google's
# Antigravity CLI) is installed with Google's own installer too, into ~/.local/bin/agy; see ensure_agy.
#
# Runs as root, from run.sh, before the daemon starts. It never runs anything as `paseo`.
# Usage: install.sh [ignored] [auto_update]   (the first argument is kept for the tests' sake)
set -euo pipefail
umask 022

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

# Echo the concrete version an npm spec resolves to, or fail if there is none. Used for dist-tags
# (`latest`, `beta`) and for the exact versions a user may pin; every version that reaches a path
# has been through here, so it is always a plain version number.
resolve_version() {
    local resolved
    resolved="$(npm view "$1" version 2>/dev/null | tr -d '\r' | tail -n 1)" || return 1
    [[ "${resolved}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]] || return 1
    printf '%s' "${resolved}"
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

main() {
    # Provider failures are logged and never stop the add-on; ensure_* already return 0, this
    # catches anything they did not.
    ensure_agent_clis || log "WARNING: agent CLI install step failed; continuing."
    ensure_grok || log "WARNING: Grok install step failed; continuing."
    ensure_agy || log "WARNING: agy install step failed; continuing."
    log "Agent CLIs are up to date."
}

# PASEO_INSTALL_ONLY=grok or =agy runs just that step, so tests do not touch npm. Unset in the add-on.
case "${PASEO_INSTALL_ONLY:-}" in
    grok) ensure_grok ;;
    agy) ensure_agy ;;
    *) main ;;
esac
