#!/usr/bin/env bash
# Unit tests for the agy step in install.sh. No network: a local manifest and a fake installer.
# Run: bash paseo/tests/agy-install.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d)"
trap 'rm -rf "${ROOT}"' EXIT
fails=0
case_n=0

# Stands in for Google's installer: takes --dir, writes agy there, and (like `agy install`) edits
# $HOME/.bashrc, which must be the throwaway HOME and never the real one.
cat > "${ROOT}/fake-install.sh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
dir=""
[ "$1" = "--dir" ] && dir="$2"
printf '%s\n' "${HOME}" >> "${CALLS}"
if [ -n "${FAIL:-}" ]; then
    exit 1
fi
echo 'export PATH=x' >> "${HOME}/.bashrc"
if [ -n "${NOBIN:-}" ]; then
    exit 0
fi
printf '#!/bin/sh\necho "%s"\n' "${NEWVER}" > "${dir}/agy"
chmod +x "${dir}/agy"
FAKE
mkdir -p "${ROOT}/m/manifests"
printf '{\n  "version": "1.2.3",\n  "url": "x",\n  "sha512": "y"\n}\n' > "${ROOT}/m/manifests/linux_amd64.json"
cp "${ROOT}/m/manifests/linux_amd64.json" "${ROOT}/m/manifests/linux_arm64.json"
mkdir -p "${ROOT}/bad/manifests"
printf '<html>nope</html>\n' > "${ROOT}/bad/manifests/linux_amd64.json"

# run <name> <auto> <machine> <manifest-base> <fail 0|1> <nobin 0|1> <seed-or-empty>
#     <want-rc> <want-installer-calls> <want-version-or-empty> <log: substring or "-">
run() {
    local name="$1" auto="$2" machine="$3" base="$4" fail="$5" nobin="$6" seed="$7"
    local want_rc="$8" want_calls="$9" want_ver="${10}" want_log="${11}"
    local home calls log rc=0 got ver="" keep_ok=1 log_ok=1 leak_ok=1
    case_n=$((case_n + 1))
    home="${ROOT}/h${case_n}"
    mkdir -p "${home}/.gemini"
    calls="${home}/calls"
    : > "${calls}"
    log="${home}/log"
    printf 'keep-me\n' > "${home}/.gemini/oauth"
    if [ -n "${seed}" ]; then
        mkdir -p "${home}/.local/bin"
        printf '#!/bin/sh\n[ "${HOME}" = "%s" ] && exit 9\necho "%s"\n' "${home}" "${seed}" > "${home}/.local/bin/agy"
        chmod +x "${home}/.local/bin/agy"
    fi
    unset FAIL NOBIN
    [ "${fail}" = "1" ] && export FAIL=1
    [ "${nobin}" = "1" ] && export NOBIN=1
    PASEO_INSTALL_ONLY=agy \
        HOME="${home}" \
        CALLS="${calls}" \
        NEWVER="1.2.3" \
        AGY_INSTALL_SH="${ROOT}/fake-install.sh" \
        AGY_MANIFEST_BASE_URL="${base}" \
        AGY_UNAME_M="${machine}" \
        bash "${HERE}/../install.sh" latest "${auto}" >"${log}" 2>&1 || rc=$?
    unset FAIL NOBIN
    # Count of installer runs; each one must have had a HOME other than the real one.
    got="$(wc -l < "${calls}" | tr -d ' ')"
    if grep -qxF "${home}" "${calls}"; then leak_ok=0; fi
    [ -e "${home}/.bashrc" ] && leak_ok=0
    if [ -x "${home}/.local/bin/agy" ]; then
        ver="$("${home}/.local/bin/agy" --version)"
    fi
    [ "$(cat "${home}/.gemini/oauth")" = "keep-me" ] || keep_ok=0
    if [ "${want_log}" = "-" ]; then
        grep -qE 'WARNING|Installing agy' "${log}" && log_ok=0
    elif [ -n "${want_log}" ] && ! grep -qF "${want_log}" "${log}"; then
        log_ok=0
    fi
    if [ "${rc}" = "${want_rc}" ] && [ "${got}" = "${want_calls}" ] && [ "${ver}" = "${want_ver}" ] \
        && [ "${keep_ok}" = 1 ] && [ "${leak_ok}" = 1 ] && [ "${log_ok}" = 1 ]; then
        echo "ok   ${name}"
    else
        echo "FAIL ${name}: rc=${rc} (want ${want_rc}), installer runs=${got} (want ${want_calls}), ver='${ver}' (want '${want_ver}'), gemini_ok=${keep_ok}, no_home_leak=${leak_ok}, log_ok=${log_ok}"
        echo "----- log -----"
        cat "${log}"
        fails=$((fails + 1))
    fi
}

OK="file://${ROOT}/m"
MISSING="file://${ROOT}/no-such"
BAD="file://${ROOT}/bad"

run "installs when missing" true x86_64 "${OK}" 0 0 "" 0 1 "1.2.3" "Installing agy 1.2.3"
run "skips when current" true x86_64 "${OK}" 0 0 "1.2.3" 0 0 "1.2.3" "-"
run "updates when older" true aarch64 "${OK}" 0 0 "1.0.0" 0 1 "1.2.3" "Installing agy 1.2.3"
run "keeps installed when auto_update off" false x86_64 "${MISSING}" 0 0 "1.0.0" 0 0 "1.0.0" "-"
run "installs missing when auto_update off" false x86_64 "${OK}" 0 0 "" 0 1 "1.2.3" "Installing agy 1.2.3"
run "skips unsupported arch" true armv7 "${OK}" 0 0 "" 0 0 "" "agy has no build for armv7"
run "resolve failure keeps the install" true x86_64 "${MISSING}" 0 0 "1.0.0" 0 0 "1.0.0" "could not resolve"
run "resolve failure with nothing installed" true amd64 "${MISSING}" 0 0 "" 0 0 "" "leaving nothing installed"
run "garbage manifest is not a version" true x86_64 "${BAD}" 0 0 "" 0 0 "" "could not resolve"
run "installer failure keeps the old binary" true x86_64 "${OK}" 1 0 "1.0.0" 0 1 "1.0.0" "could not install agy 1.2.3"
run "installer without a binary keeps the old one" true x86_64 "${OK}" 0 1 "1.0.0" 0 1 "1.0.0" "could not install agy 1.2.3"
run "amd64 alias" true AMD64 "${OK}" 0 0 "" 0 1 "1.2.3" "(amd64, installed: none)"
run "arm64 alias" true ARM64 "${OK}" 0 0 "" 0 1 "1.2.3" "(arm64, installed: none)"
# The seeded agy exits 9 when run with the real HOME: the probe must use a throwaway one.
run "probe does not use the real HOME" false x86_64 "${MISSING}" 0 0 "1.0.0" 0 0 "1.0.0" "-"

if [ "${fails}" = 0 ]; then
    echo "all passed"
else
    echo "${fails} failed"
    exit 1
fi
