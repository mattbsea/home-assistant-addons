#!/usr/bin/env bash
# Build the Paseo daemon + web UI from a git ref of the fork and make it the one run.sh starts.
#
# Usage: build-fork.sh <repo-url> <ref> [rebuild: true|false]
#
# Layout under ${DEV_ROOT} (default /data/paseo-dev, so it survives restarts and add-on updates):
#   git/            bare repository used as a fetch cache (depth-1 fetches of the ref only)
#   builds/<sha>/   one finished build per commit: the source tree with node_modules and dist
#   current         symlink to the build that runs
#   previous        symlink to the build that ran before, kept as a rollback target
#   status.json     what run.sh and the sidebar panel show: repo, ref, commit, state, last error
#   last-build.log  output of the most recent build attempt
#
# A restart builds only when the ref now points at a commit that has no finished build (or when
# rebuild is true). A failed build never touches the build that is running: it is reported in the
# log and in status.json, and the previous good build keeps starting. Exits non-zero only when there
# is no usable build at all.
#
# Runs as root from run.sh. The fork's code is fetched, installed and built as the `paseo` user
# (gosu), never as root. PASEO_DEV_ROOT, PASEO_SERVER_ENTRY_FILE and PASEO_WEB_ASSETS move the paths
# off their defaults so the script can run as a normal user in tests; run.sh sets none of them.
set -uo pipefail
umask 022

DEV_ROOT="${PASEO_DEV_ROOT:-/data/paseo-dev}"
SERVER_ENTRY_FILE="${PASEO_SERVER_ENTRY_FILE:-/etc/paseo-server-entry}"
WEB_ASSETS="${PASEO_WEB_ASSETS:-/opt/paseo-addon/web}"
SERVER_ENTRY_REL="packages/server/dist/scripts/supervisor-entrypoint.js"
WEB_UI_REL="packages/server/dist/server/web-ui"
# Free space a build needs; PASEO_DEV_MIN_FREE_MB lowers it for tests.
MIN_FREE_MB="${PASEO_DEV_MIN_FREE_MB:-8192}"

REPO="${1:-}"
REF="${2:-}"
REBUILD="${3:-false}"
case "${REBUILD}" in true | 1 | yes | on) REBUILD=1 ;; *) REBUILD=0 ;; esac

STATUS_FILE="${DEV_ROOT}/status.json"
BUILD_LOG="${DEV_ROOT}/last-build.log"
TMP_DIR=""

log() {
    echo "[paseo-dev] $*"
}

# Runs a command as the `paseo` user when started as root, as the current user otherwise.
as_paseo() {
    if [ "$(id -u)" -eq 0 ]; then
        gosu paseo "$@"
    else
        "$@"
    fi
}

cleanup() {
    [ -z "${TMP_DIR}" ] || rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

# A URL with user:password@ is rejected below, but it must not be logged or stored on the way.
mask_url() {
    printf '%s' "${1//\/\/*@/\/\/***@}"
}

# --- Input checks --------------------------------------------------------------------------------
# Both end up as git arguments, so only plain URL / ref characters are allowed and neither can look
# like an option or climb out of a directory. No '@' in the repo: a user:password@ URL would be logged
# and written to status.json, and the build has no use for credentials.
valid_repo() {
    [[ "$1" =~ ^https://[A-Za-z0-9._~:/%+-]+$ ]] && [[ "$1" != *..* ]]
}
valid_ref() {
    [[ "$1" =~ ^[A-Za-z0-9._/+@-]+$ ]] && [[ "$1" != -* ]] && [[ "$1" != *..* ]] && [[ "$1" != */ ]]
}

# --- status.json ---------------------------------------------------------------------------------
# write_status <state> <error-or-empty>   state: ok | building | failed | none
# repo/ref/commit are those of the build that runs (current), plus the ref that was asked for
# (requested: repo, ref, the commit it resolved to once known, and when the build started). The
# sidebar panel reads this and, while the state is building, the tail of ${BUILD_LOG}.
BUILD_STARTED_AT=""
write_status() {
    local state="$1" error="$2" run_repo="" run_commit="" run_ref="" built_at="" version=""
    if [ -f "${DEV_ROOT}/current/.build-info.json" ]; then
        run_repo="$(jq -r '.repo // ""' "${DEV_ROOT}/current/.build-info.json")"
        run_ref="$(jq -r '.ref // ""' "${DEV_ROOT}/current/.build-info.json")"
        run_commit="$(jq -r '.commit // ""' "${DEV_ROOT}/current/.build-info.json")"
        built_at="$(jq -r '.builtAt // ""' "${DEV_ROOT}/current/.build-info.json")"
        version="$(jq -r '.version // ""' "${DEV_ROOT}/current/.build-info.json")"
    fi
    mkdir -p "${DEV_ROOT}"
    jq -n --arg state "${state}" --arg error "${error}" \
        --arg wantRepo "$(mask_url "${REPO}")" --arg wantRef "${REF}" \
        --arg repo "${run_repo}" --arg ref "${run_ref}" --arg commit "${run_commit}" \
        --arg builtAt "${built_at}" --arg version "${version}" \
        --arg wantCommit "${COMMIT:-}" --arg startedAt "${BUILD_STARTED_AT:-}" \
        --arg updatedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{state: $state, error: $error, requested: {repo: $wantRepo, ref: $wantRef, commit: $wantCommit, startedAt: $startedAt},
          running: {repo: $repo, ref: $ref, commit: $commit, builtAt: $builtAt, paseoVersion: $version},
          updatedAt: $updatedAt}' > "${STATUS_FILE}.new" \
        && mv -f "${STATUS_FILE}.new" "${STATUS_FILE}"
}

# Echo the running commit, if there is a current build.
current_commit() {
    [ -f "${DEV_ROOT}/current/.build-info.json" ] || return 1
    jq -er '.commit' "${DEV_ROOT}/current/.build-info.json"
}

# Fail the step: log the reason, record it, and carry on with the previous good build if there is
# one. Never returns when there is nothing to fall back to.
fail() {
    local reason="$1" commit
    log "ERROR: ${reason}"
    if commit="$(current_commit)"; then
        log "WARNING: keeping the previous good build (commit ${commit}); fix the problem and restart to try again."
        write_status failed "${reason}"
        activate_current
        exit 0
    fi
    log "ERROR: there is no earlier build to fall back to, so the daemon cannot start."
    write_status none "${reason}"
    exit 1
}

# Point upstream's entrypoint at the daemon of the current build.
activate_current() {
    local entry="${DEV_ROOT}/current/${SERVER_ENTRY_REL}"
    if [ ! -f "${entry}" ] || ! node --check "${entry}"; then
        log "ERROR: ${entry} is missing or does not parse."
        exit 1
    fi
    printf '%s\n' "${entry}" > "${SERVER_ENTRY_FILE}"
}

# --- Web UI patch --------------------------------------------------------------------------------
# Copied from the production add-on's install.sh. Makes the bundled web UI configure itself for this
# add-on's daemon: add the setup page next to the app and a small redirect to it (only when the
# browser has no saved hosts) at the top of <head>. A fork whose index.html no longer matches only
# loses the redirect; the app itself is untouched.
patch_web_ui() {
    local web_ui="$1/${WEB_UI_REL}" snippet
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
}

# --- Build ---------------------------------------------------------------------------------------
# Build the fetched commit in TMP_DIR. Returns non-zero with a reason in BUILD_ERROR.
BUILD_ERROR=""
build_commit() {
    local commit="$1" short="${1:0:12}" npm_cache free_mb
    TMP_DIR="${DEV_ROOT}/.tmp-${short}.$$"
    rm -rf "${TMP_DIR}"
    mkdir -p "${TMP_DIR}"
    [ "$(id -u)" -ne 0 ] || chown paseo:paseo "${TMP_DIR}"
    : > "${BUILD_LOG}"

    free_mb="$(df -Pm "${DEV_ROOT}" | awk 'NR==2 {print $4}')"
    if [ "${free_mb:-0}" -lt "${MIN_FREE_MB}" ]; then
        BUILD_ERROR="only ${free_mb:-0} MB free in ${DEV_ROOT}; a build needs about ${MIN_FREE_MB} MB (the full tree is ~6 GB before it is reduced). Free some space and restart."
        return 1
    fi
    log "Building ${REPO} @ ${REF} (${commit}). A first build installs about 2 GB of npm packages and takes 10-20 minutes; later restarts reuse it."
    if ! as_paseo git --git-dir="${DEV_ROOT}/git" archive --format=tar "${commit}" | as_paseo tar -x -C "${TMP_DIR}"; then
        BUILD_ERROR="could not unpack ${commit} from the fetched repository"
        return 1
    fi

    npm_cache="${TMP_DIR}/.npm-cache"
    # Same recipe as upstream's docker/base/Dockerfile. `prepare` installs git hooks, which is
    # meaningless without a .git directory. ONNXRUNTIME_NODE_INSTALL=skip avoids a large optional
    # download the daemon does not need.
    local rc
    # The fork's install scripts and build run with a clean environment and a scratch HOME: not the
    # agent API keys and tokens from the add-on options, and not the home with the agent logins.
    mkdir -p "${TMP_DIR}/.home"
    [ "$(id -u)" -ne 0 ] || chown paseo:paseo "${TMP_DIR}/.home"
    as_paseo env -i PATH="${PATH}" HOME="${TMP_DIR}/.home" LANG=C.UTF-8 TMPDIR="${TMP_DIR}/.home" \
        ONNXRUNTIME_NODE_INSTALL=skip NPM_CONFIG_CACHE="${npm_cache}" CI=1 \
        bash -e -c '
        cd "$1"
        jq "del(.scripts.prepare)" package.json > package.json.new
        mv package.json.new package.json
        echo "[paseo-dev] npm ci"
        npm ci --no-audit --no-fund --loglevel=warn
        echo "[paseo-dev] npm run build:server"
        npm run build:server
        echo "[paseo-dev] npm run build:daemon-web-ui"
        npm run build:daemon-web-ui
    ' _ "${TMP_DIR}" < /dev/null 2>&1 | tee -a "${BUILD_LOG}"
    rc="${PIPESTATUS[0]}"
    # Both products must exist as well: a build that exits 0 without them is still a failed build.
    if [ "${rc}" -ne 0 ] || [ ! -f "${TMP_DIR}/${SERVER_ENTRY_REL}" ] \
        || [ ! -f "${TMP_DIR}/${WEB_UI_REL}/index.html" ]; then
        BUILD_ERROR="the build of ${commit:0:12} failed (see the log above; the full output is in ${BUILD_LOG})"
        return 1
    fi
    return 0
}

# Reduce the finished build to what the daemon and CLI load, the way upstream's docker/base/Dockerfile
# does: scripts/trace-daemon.mjs lists those files (static module tracing), and only they are copied.
# The full tree is about 6 GB (Expo, React Native, Electron and ML packages for the apps); the daemon
# needs a few hundred MB. A ref without that script, or a trace that fails, keeps the full tree.
slim_build() {
    local out="${TMP_DIR}.slim" files="${TMP_DIR}.files"
    if [ ! -f "${TMP_DIR}/scripts/trace-daemon.mjs" ]; then
        log "WARNING: this ref has no scripts/trace-daemon.mjs; keeping the full build tree (larger on disk)."
        return 0
    fi
    rm -rf "${out}" "${files}"
    mkdir -p "${out}"
    [ "$(id -u)" -ne 0 ] || chown paseo:paseo "${out}"
    if as_paseo bash -e -c '
        cd "$1"
        node scripts/trace-daemon.mjs > "$3" 2>> "$4"
        grep -v "^$" "$3" | tar --no-recursion -T - -cf - | tar -xf - -C "$2"
        cp package.json "$2/"
        mkdir -p "$2/packages/server/dist/server"
        cp -r packages/server/dist/server/web-ui "$2/packages/server/dist/server/"
    ' _ "${TMP_DIR}" "${out}" "${files}" "${BUILD_LOG}" \
        && [ -f "${out}/${SERVER_ENTRY_REL}" ] && [ -f "${out}/${WEB_UI_REL}/index.html" ] \
        && node --check "${out}/${SERVER_ENTRY_REL}"; then
        rm -rf "${TMP_DIR}" "${files}"
        mv "${out}" "${TMP_DIR}"
        log "Reduced the build to the files the daemon loads ($(du -sh "${TMP_DIR}" | cut -f1))."
    else
        log "WARNING: could not reduce the build to the daemon's files; keeping the full build tree."
        rm -rf "${out}" "${files}"
    fi
}

# --- Main ----------------------------------------------------------------------------------------
if [ -z "${REPO}" ] || [ -z "${REF}" ]; then
    log "ERROR: usage: build-fork.sh <repo-url> <ref> [rebuild]"
    exit 2
fi
mkdir -p "${DEV_ROOT}/builds"
[ "$(id -u)" -ne 0 ] || chown paseo:paseo "${DEV_ROOT}" "${DEV_ROOT}/builds"

log "Repository: $(mask_url "${REPO}")"
log "Ref:        ${REF}"
if ! valid_repo "${REPO}"; then
    fail "the repo option must be an https:// URL without spaces or '..' (got '$(mask_url "${REPO}")')."
fi
if ! valid_ref "${REF}"; then
    fail "the ref option must be a branch, tag or full commit SHA (letters, digits and . _ / + @ -), not starting with '-' (got '${REF}')."
fi

# Fetch only the ref, one commit deep. A branch, a tag and a full commit SHA all work (GitHub serves
# reachable commits by SHA); an abbreviated SHA does not.
if [ ! -d "${DEV_ROOT}/git" ]; then
    as_paseo git init --bare --quiet "${DEV_ROOT}/git" || fail "could not create the git cache in ${DEV_ROOT}/git."
fi
[ "$(id -u)" -ne 0 ] || chown -R paseo:paseo "${DEV_ROOT}/git"
if ! as_paseo env GIT_TERMINAL_PROMPT=0 git --git-dir="${DEV_ROOT}/git" fetch --quiet --depth 1 --force -- "${REPO}" "${REF}"; then
    fail "could not fetch '${REF}' from ${REPO} (wrong name, no network, or a private repository)."
fi
COMMIT="$(as_paseo git --git-dir="${DEV_ROOT}/git" rev-parse --verify "FETCH_HEAD^{commit}" 2>/dev/null)" \
    || fail "'${REF}' in ${REPO} did not resolve to a commit."
[[ "${COMMIT}" =~ ^[0-9a-f]{40}$ ]] || fail "'${REF}' resolved to '${COMMIT}', which is not a commit SHA."
log "Resolved:   ${COMMIT}"

TARGET="${DEV_ROOT}/builds/${COMMIT}"
RUNNING="$(current_commit || true)"
RUNNING_REPO="$(jq -r '.repo // ""' "${DEV_ROOT}/current/.build-info.json" 2>/dev/null || true)"
# A finished build of this commit from this repo is reused unless a rebuild was asked for.
if [ -f "${TARGET}/.build-info.json" ] && [ "$(jq -r '.repo' "${TARGET}/.build-info.json")" = "${REPO}" ] && [ "${REBUILD}" != 1 ]; then
    log "Commit ${COMMIT:0:12} is already built; nothing to do (set rebuild_on_start to force a rebuild)."
else
    [ "${REBUILD}" != 1 ] || log "rebuild_on_start is on: rebuilding even if ${COMMIT:0:12} is already built."
    BUILD_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    write_status building ""
    if ! build_commit "${COMMIT}"; then
        fail "${BUILD_ERROR}"
    fi
    slim_build
    patch_web_ui "${TMP_DIR}"
    rm -rf "${TMP_DIR}/.npm-cache" "${TMP_DIR}/.home"
    VERSION="$(node -p "require('${TMP_DIR}/package.json').version" 2>/dev/null || true)"
    jq -n --arg repo "${REPO}" --arg ref "${REF}" --arg commit "${COMMIT}" --arg version "${VERSION}" \
        --arg builtAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{repo: $repo, ref: $ref, commit: $commit, version: $version, builtAt: $builtAt}' \
        > "${TMP_DIR}/.build-info.json"
    # Moved into place only once complete, so a half-built tree is never picked up.
    # A rebuild of the commit that is running replaces the directory `current` points at: move the old
    # one aside first and put it back if the new one cannot be moved in.
    rm -rf "${TARGET}.old"
    [ ! -e "${TARGET}" ] || mv "${TARGET}" "${TARGET}.old"
    if ! mv "${TMP_DIR}" "${TARGET}"; then
        [ ! -e "${TARGET}.old" ] || mv "${TARGET}.old" "${TARGET}"
        fail "could not move the finished build into ${TARGET}."
    fi
    rm -rf "${TARGET}.old"
    TMP_DIR=""
    log "Built ${COMMIT:0:12} (Paseo ${VERSION:-unknown})."
fi

# Record the ref that selected this commit (a branch can move to a commit that is already built).
if [ "$(jq -r '.ref' "${TARGET}/.build-info.json")" != "${REF}" ]; then
    jq --arg ref "${REF}" '.ref = $ref' "${TARGET}/.build-info.json" > "${TARGET}/.build-info.json.new" \
        && mv -f "${TARGET}/.build-info.json.new" "${TARGET}/.build-info.json"
fi

if [ "${RUNNING}" != "${COMMIT}" ] || [ "${RUNNING_REPO}" != "${REPO}" ] || [ "${REBUILD}" = 1 ]; then
    if [ -n "${RUNNING}" ] && [ "${RUNNING}" != "${COMMIT}" ]; then
        ln -sfn "$(readlink "${DEV_ROOT}/current")" "${DEV_ROOT}/previous"
    fi
    ln -sfn "${TARGET}" "${DEV_ROOT}/current.new"
    mv -T -f "${DEV_ROOT}/current.new" "${DEV_ROOT}/current"
fi

# Keep the current build and the previous one (a rollback target); drop the rest and any leftovers
# of an interrupted build.
find "${DEV_ROOT}" -mindepth 1 -maxdepth 1 -name '.tmp-*' -exec rm -rf {} +
KEEP_A="$(readlink -f "${DEV_ROOT}/current")"
KEEP_B="$(readlink -f "${DEV_ROOT}/previous" 2>/dev/null || true)"
for dir in "${DEV_ROOT}"/builds/*/; do
    dir="${dir%/}"
    [ -d "${dir}" ] || continue
    if [ "${dir}" != "${KEEP_A}" ] && [ "${dir}" != "${KEEP_B}" ]; then
        log "Removing the older build ${dir##*/}."
        rm -rf "${dir:?}"
    fi
done

write_status ok ""
activate_current
log "Ready: ${REPO} @ ${REF} = ${COMMIT}"
