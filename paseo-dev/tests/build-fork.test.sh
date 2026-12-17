#!/usr/bin/env bash
# Tests for build-fork.sh with a tiny fake monorepo (no dependencies, so `npm ci` needs no network).
# The https:// URL the script requires is mapped to a local directory with git's url.<base>.insteadOf.
# Run: bash paseo-dev/tests/build-fork.test.sh
# The checks pass `$(condition; echo $?)` to check(); the style notes about that and about ls/quotes are intended.
# shellcheck disable=SC2319,SC2016,SC2012,SC2010,SC2001
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d)"
trap 'rm -rf "${ROOT}"' EXIT
fails=0
SRC="${ROOT}/src"
URL="https://example.test/fork/paseo"

export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.${SRC}.insteadOf" GIT_CONFIG_VALUE_0="${URL}"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export PASEO_DEV_ROOT="${ROOT}/dev" PASEO_SERVER_ENTRY_FILE="${ROOT}/entry" PASEO_WEB_ASSETS="${HERE}/../web" PASEO_DEV_MIN_FREE_MB=1

ok_pkg() {
    cat <<JSON
{"name":"fake-paseo","version":"$1","scripts":{"prepare":"exit 99",
"build:server":"mkdir -p packages/server/dist/scripts && echo 'process.exit(0)' > packages/server/dist/scripts/supervisor-entrypoint.js",
"build:daemon-web-ui":"mkdir -p packages/server/dist/server/web-ui && echo '<!doctype html><html><head><title>x</title></head><body></body></html>' > packages/server/dist/server/web-ui/index.html"}}
JSON
}
bad_pkg() {
    echo '{"name":"fake-paseo","version":"9.9.9","scripts":{"build:server":"echo boom; exit 1","build:daemon-web-ui":"true"}}'
}
mkdir -p "${SRC}"
git -C "${SRC}" init -q -b main
echo '{"name":"fake-paseo","lockfileVersion":3,"requires":true,"packages":{"":{"name":"fake-paseo"}}}' > "${SRC}/package-lock.json"
commit() {
    git -C "${SRC}" add -A && git -C "${SRC}" commit -q -m "$1" && git -C "${SRC}" rev-parse HEAD
}
ok_pkg 1.0.0 > "${SRC}/package.json"
C1="$(commit one)"
git -C "${SRC}" checkout -q -b feature
ok_pkg 2.0.0 > "${SRC}/package.json"
# Stands in for upstream's scripts/trace-daemon.mjs: lists the files the daemon needs.
mkdir -p "${SRC}/scripts"
cat > "${SRC}/scripts/trace-daemon.mjs" <<'TRACE'
console.log("packages/server/dist/scripts/supervisor-entrypoint.js\n");
TRACE
echo big > "${SRC}/unneeded.bin"
C2="$(commit two)"
git -C "${SRC}" checkout -q -b broken main
bad_pkg > "${SRC}/package.json"
C3="$(commit broken)"
git -C "${SRC}" tag v1 "${C1}"

# build <ref> [rebuild]  -> sets RC and OUT
build() {
    OUT="$(bash "${HERE}/../build-fork.sh" "${URL}" "$1" "${2:-false}" 2>&1)"
    RC=$?
}
check() { # check <name> <condition-exit-status>
    if [ "$2" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1"; echo "${OUT}" | sed 's/^/     | /'; fails=$((fails + 1)); fi
}
status() { jq -r "$1" "${PASEO_DEV_ROOT}/status.json"; }
has() { grep -qF -- "$1" <<<"${OUT}"; }

build main
check "first build exits 0" "${RC}"
check "status ok with the resolved commit" "$([ "$(status .state)" = ok ] && [ "$(status .running.commit)" = "${C1}" ]; echo $?)"
check "status records repo, ref and Paseo version" "$([ "$(status .running.repo)" = "${URL}" ] && [ "$(status .running.ref)" = main ] && [ "$(status .running.paseoVersion)" = 1.0.0 ]; echo $?)"
check "entry file points at the build" "$([ "$(cat "${PASEO_SERVER_ENTRY_FILE}")" = "${PASEO_DEV_ROOT}/current/packages/server/dist/scripts/supervisor-entrypoint.js" ]; echo $?)"
check "log prints repo, ref and commit" "$(has "Repository: ${URL}" && has "Ref:        main" && has "Resolved:   ${C1}"; echo $?)"
check "setup page and redirect added to the web UI" "$(grep -q 'paseo-setup.html' "${PASEO_DEV_ROOT}/current/packages/server/dist/server/web-ui/index.html" && [ -f "${PASEO_DEV_ROOT}/current/packages/server/dist/server/web-ui/paseo-setup.html" ]; echo $?)"
check "prepare script (git hooks) removed from the build" "$([ "$(jq -r '.scripts.prepare // "none"' "${PASEO_DEV_ROOT}/current/package.json")" = none ]; echo $?)"
check "a ref without trace-daemon.mjs keeps the full tree, with a warning" "$(has "no scripts/trace-daemon.mjs; keeping the full build tree"; echo $?)"
check "build log kept" "$([ -s "${PASEO_DEV_ROOT}/last-build.log" ]; echo $?)"

build main
check "restart on the same commit does not rebuild" "$(has "already built" && ! has "npm ci"; echo $?)"
check "...and still succeeds" "${RC}"

build main true
check "rebuild_on_start rebuilds the same commit" "$(has "rebuilding even if" && has "npm ci"; echo $?)"

build feature
check "a new ref builds and becomes current" "$([ "${RC}" -eq 0 ] && [ "$(status .running.commit)" = "${C2}" ] && [ "$(status .running.paseoVersion)" = 2.0.0 ]; echo $?)"
check "the previous build is kept as a rollback target" "$([ "$(readlink -f "${PASEO_DEV_ROOT}/previous")" = "${PASEO_DEV_ROOT}/builds/${C1}" ]; echo $?)"

check "a ref with trace-daemon.mjs is reduced to the traced files" "$(has "Reduced the build" && [ ! -e "${PASEO_DEV_ROOT}/current/unneeded.bin" ] && [ -f "${PASEO_DEV_ROOT}/current/packages/server/dist/server/web-ui/index.html" ] && grep -q paseo-setup.html "${PASEO_DEV_ROOT}/current/packages/server/dist/server/web-ui/index.html"; echo $?)"
build "${C1}"
check "a full commit SHA works" "$([ "${RC}" -eq 0 ] && [ "$(status .running.commit)" = "${C1}" ] && [ "$(status .running.ref)" = "${C1}" ]; echo $?)"
check "...and reuses the kept build" "$(has "already built"; echo $?)"

build v1
check "a tag works" "$([ "${RC}" -eq 0 ] && [ "$(status .running.commit)" = "${C1}" ] && [ "$(status .running.ref)" = v1 ]; echo $?)"

build broken
check "a failing build exits 0 when a good build exists" "${RC}"
check "...keeps the previous good build running" "$([ "$(status .running.commit)" = "${C1}" ] && [ "$(cat "${PASEO_SERVER_ENTRY_FILE}")" = "${PASEO_DEV_ROOT}/current/packages/server/dist/scripts/supervisor-entrypoint.js" ]; echo $?)"
check "...and says so" "$(has "ERROR: the build of ${C3:0:12} failed" && has "keeping the previous good build (commit ${C1})"; echo $?)"
check "...and records the failure with the requested ref" "$([ "$(status .state)" = failed ] && [ "$(status .requested.ref)" = broken ] && status .error | grep -q failed; echo $?)"
check "no half-built tree is left" "$(! ls -A "${PASEO_DEV_ROOT}" | grep -q '^\.tmp-'; echo $?)"

build no-such-branch
check "a ref that does not exist keeps the good build" "$([ "${RC}" -eq 0 ] && has "could not fetch 'no-such-branch'" && [ "$(status .running.commit)" = "${C1}" ]; echo $?)"

for bad in "-oops" "a..b" "a b" 'a;b' '$(x)' "x/"; do
    build "${bad}"
    check "ref '${bad}' is rejected without fetching" "$(has "ref option must be" && ! has "Resolved:"; echo $?)"
done
OUT="$(bash "${HERE}/../build-fork.sh" "http://example.test/x" main false 2>&1)"; RC=$?
check "a non-https repo is rejected" "$(has "repo option must be an https:// URL"; echo $?)"
OUT="$(bash "${HERE}/../build-fork.sh" "https://user:secret@example.test/x" main false 2>&1)"; RC=$?
check "a repo URL with credentials is rejected, and the secret is neither logged nor stored" "$(has "repo option must be an https:// URL" && ! has "secret" && ! grep -q secret "${PASEO_DEV_ROOT}/status.json"; echo $?)"
OUT="$(bash "${HERE}/../build-fork.sh" "https://example.test/x y" main false 2>&1)"; RC=$?
check "a repo URL with a space is rejected" "$(has "repo option must be an https:// URL"; echo $?)"

# The build must not see the add-on's secrets: its environment is scrubbed.
rm -rf "${PASEO_DEV_ROOT}"
git -C "${SRC}" checkout -q feature
cat > "${SRC}/package.json" <<'JSON'
{"name":"fake-paseo","version":"3.0.0","scripts":{
"build:server":"mkdir -p packages/server/dist/scripts && echo 'process.exit(0)' > packages/server/dist/scripts/supervisor-entrypoint.js && env > env-dump.txt",
"build:daemon-web-ui":"mkdir -p packages/server/dist/server/web-ui && echo '<html><head></head></html>' > packages/server/dist/server/web-ui/index.html"}}
JSON
cat > "${SRC}/scripts/trace-daemon.mjs" <<'TRACE'
console.log("packages/server/dist/scripts/supervisor-entrypoint.js\nenv-dump.txt\n");
TRACE
git -C "${SRC}" checkout -q -b envcheck2
C4="$(commit envcheck)"
ANTHROPIC_API_KEY=sk-test-secret OPENAI_API_KEY=sk-other-secret SUPERVISOR_TOKEN=tok build envcheck2
check "the fork's build does not see API keys or the Supervisor token" "$([ "${RC}" -eq 0 ] && [ -s "${PASEO_DEV_ROOT}/current/env-dump.txt" ] && ! grep -q "secret\|SUPERVISOR\|ANTHROPIC\|OPENAI" "${PASEO_DEV_ROOT}/current/env-dump.txt"; echo $?)"
check "...and runs with a scratch HOME, not the caller's" "$(grep -q '^HOME=.*/\.home$' "${PASEO_DEV_ROOT}/current/env-dump.txt"; echo $?)"

# Rebuilding the commit that is running swaps the directory `current` points at.
rm -rf "${PASEO_DEV_ROOT}"; build envcheck2
build envcheck2 true
check "rebuild of the running commit replaces it, leaves no .old and still starts" "$([ "${RC}" -eq 0 ] && [ "$(status .state)" = ok ] && [ -f "${PASEO_DEV_ROOT}/current/packages/server/dist/scripts/supervisor-entrypoint.js" ] && [ ! -e "${PASEO_DEV_ROOT}/builds/${C4}.old" ]; echo $?)"

# Too little free space is reported clearly, with the previous build kept.
PASEO_DEV_MIN_FREE_MB=99999999 build main
check "too little free space fails clearly and keeps the running build" "$(has "MB free in" && [ "$(status .running.commit)" = "${C4}" ]; echo $?)"

# Nothing to fall back to: a broken first build must fail the start.
rm -rf "${PASEO_DEV_ROOT}" "${PASEO_SERVER_ENTRY_FILE}"
build broken
check "a failing first build exits non-zero" "$([ "${RC}" -ne 0 ]; echo $?)"
check "...with a clear message and state none" "$(has "no earlier build to fall back to" && [ "$(status .state)" = none ] && [ ! -e "${PASEO_SERVER_ENTRY_FILE}" ]; echo $?)"

# Old builds are pruned: only current and previous stay.
rm -rf "${PASEO_DEV_ROOT}"
build main; build feature; build "${C1}"; build feature
check "only the current and the previous build are kept" "$([ "$(ls "${PASEO_DEV_ROOT}/builds" | wc -l)" -eq 2 ]; echo $?)"

# While a build runs, status.json says building, with the repo, requested ref, resolved commit and start time.
rm -rf "${PASEO_DEV_ROOT}"
git -C "${SRC}" checkout -q feature
cat > "${SRC}/package.json" <<JSON
{"name":"fake-paseo","version":"4.0.0","scripts":{
"build:server":"cp ${PASEO_DEV_ROOT}/status.json ${ROOT}/during-build.json && cp ${PASEO_DEV_ROOT}/last-build.log ${ROOT}/during-build.log; mkdir -p packages/server/dist/scripts && echo 'process.exit(0)' > packages/server/dist/scripts/supervisor-entrypoint.js",
"build:daemon-web-ui":"mkdir -p packages/server/dist/server/web-ui && echo '<html><head></head></html>' > packages/server/dist/server/web-ui/index.html"}}
JSON
cat > "${SRC}/scripts/trace-daemon.mjs" <<'TRACE'
console.log("packages/server/dist/scripts/supervisor-entrypoint.js\n");
TRACE
git -C "${SRC}" checkout -q -b progress
C5="$(commit progress)"
build progress
check "status.json says building during the build, with repo, ref, commit and start time" "$([ "${RC}" -eq 0 ] && [ "$(jq -r .state "${ROOT}/during-build.json")" = building ] && [ "$(jq -r .requested.ref "${ROOT}/during-build.json")" = progress ] && [ "$(jq -r .requested.commit "${ROOT}/during-build.json")" = "${C5}" ] && [ "$(jq -r .requested.repo "${ROOT}/during-build.json")" = "${URL}" ] && jq -e '.requested.startedAt | test("^[0-9]{4}-")' "${ROOT}/during-build.json" >/dev/null; echo $?)"
check "...and the build log exists while it runs, and the final state is ok" "$([ -f "${ROOT}/during-build.log" ] && [ "$(status .state)" = ok ]; echo $?)"

if [ "${fails}" -eq 0 ]; then echo "all passed"; else echo "${fails} failed"; exit 1; fi
