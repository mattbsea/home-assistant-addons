#!/usr/bin/env bash
# Unit tests for the Grok step in install.sh. No network: a local channel file and a fake installer.
# Run: bash paseo-dev/tests/grok-install.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d)"
trap 'rm -rf "${ROOT}"' EXIT
fails=0
case_n=0

cat > "${ROOT}/fake-install.sh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$1" >> "${CALLS}"
if [ -n "${FAIL:-}" ]; then
    exit 1
fi
mkdir -p "${HOME}/.grok/bin"
printf '#!/bin/sh\necho "grok %s (test) [stable]"\n' "$1" > "${HOME}/.grok/bin/grok"
chmod +x "${HOME}/.grok/bin/grok"
FAKE
chmod +x "${ROOT}/fake-install.sh"
printf '%s\n' "1.2.3" > "${ROOT}/stable"
printf '%s\n' "<html>not a version</html>" > "${ROOT}/garbage"

# run <name> <auto true|false> <machine> <channel-url> <fail 0|1> <seed-version-or-empty>
#     <want-rc> <want-calls> <want-installed-or-empty> <log: substring, or "-" for silence>
run() {
    local name="$1" auto="$2" machine="$3" channel="$4" fail="$5" seed="$6"
    local want_rc="$7" want_calls="$8" want_ver="$9" want_log="${10}"
    local home calls log rc=0 got ver="" auth_ok=1 log_ok=1
    case_n=$((case_n + 1))
    home="${ROOT}/h${case_n}"
    mkdir -p "${home}"
    calls="${home}/calls"
    : > "${calls}"
    log="${home}/log"
    if [ -n "${seed}" ]; then
        mkdir -p "${home}/.grok/bin"
        printf '#!/bin/sh\necho "grok %s (b06756fd6256) [stable]"\n' "${seed}" > "${home}/.grok/bin/grok"
        chmod +x "${home}/.grok/bin/grok"
        printf 'keep-me\n' > "${home}/.grok/auth.json"
    fi
    # A prefix assignment has to be written literally; an expanded "FAIL=1" is run as a command.
    unset FAIL
    if [ "${fail}" = "1" ]; then
        export FAIL=1
    fi
    PASEO_INSTALL_ONLY=grok \
        HOME="${home}" \
        CALLS="${calls}" \
        GROK_INSTALL_SH="${ROOT}/fake-install.sh" \
        GROK_CHANNEL_URL="${channel}" \
        GROK_UNAME_M="${machine}" \
        bash "${HERE}/../install.sh" latest "${auto}" >"${log}" 2>&1 || rc=$?
    unset FAIL
    got="$(cat "${calls}")"
    ver=""
    if [ -x "${home}/.grok/bin/grok" ]; then
        ver="$("${home}/.grok/bin/grok" --version | sed -n 's/.*\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')"
    fi
    if [ -n "${seed}" ] && [ "$(cat "${home}/.grok/auth.json" 2>/dev/null)" != "keep-me" ]; then
        auth_ok=0
    fi
    if [ "${want_log}" = "-" ]; then
        if grep -qE 'WARNING|Installing Grok' "${log}"; then
            log_ok=0
        fi
    elif [ -n "${want_log}" ] && ! grep -qF "${want_log}" "${log}"; then
        log_ok=0
    fi
    if [ "${rc}" = "${want_rc}" ] && [ "${got}" = "${want_calls}" ] && [ "${ver}" = "${want_ver}" ] \
        && [ "${auth_ok}" = "1" ] && [ "${log_ok}" = "1" ]; then
        echo "ok   ${name}"
    else
        echo "FAIL ${name}: rc=${rc} (want ${want_rc}), calls='${got}' (want '${want_calls}'), ver='${ver}' (want '${want_ver}'), auth_ok=${auth_ok}, log_ok=${log_ok}"
        echo "----- log -----"
        cat "${log}"
        fails=$((fails + 1))
    fi
}

STABLE="file://${ROOT}/stable"
MISSING="file://${ROOT}/no-such-channel"
GARBAGE="file://${ROOT}/garbage"

run "installs when missing" true x86_64 "${STABLE}" 0 "" 0 "1.2.3" "1.2.3" "Installing Grok 1.2.3"
run "skips when current" true x86_64 "${STABLE}" 0 "1.2.3" 0 "" "1.2.3" "-"
run "updates when older and keeps auth" true aarch64 "${STABLE}" 0 "1.0.0" 0 "1.2.3" "1.2.3" "Installing Grok 1.2.3"
run "keeps installed when auto_update off" false x86_64 "${MISSING}" 0 "1.0.0" 0 "" "1.0.0" "-"
run "installs missing when auto_update off" false x86_64 "${STABLE}" 0 "" 0 "1.2.3" "1.2.3" "Installing Grok 1.2.3"
run "skips unsupported arch" true armv7 "${STABLE}" 0 "" 0 "" "" "Grok has no build for armv7"
run "resolve failure keeps the install" true x86_64 "${MISSING}" 0 "1.0.92" 0 "" "1.0.92" "could not resolve"
run "resolve failure with nothing installed" true amd64 "${MISSING}" 0 "" 0 "" "" "leaving nothing installed"
run "installer failure keeps the old binary" true x86_64 "${STABLE}" 1 "1.0.92" 0 "1.2.3" "1.0.92" "could not install Grok 1.2.3"
run "garbage channel is not a version" true ARM64 "${GARBAGE}" 0 "" 0 "" "" "could not resolve"
run "amd64 alias" true AMD64 "${STABLE}" 0 "" 0 "1.2.3" "1.2.3" "(x86_64, installed: none)"
run "arm64 alias" true arm64 "${STABLE}" 0 "" 0 "1.2.3" "1.2.3" "(aarch64, installed: none)"

if [ "${fails}" = 0 ]; then
    echo "all passed"
else
    echo "${fails} failed"
    exit 1
fi
