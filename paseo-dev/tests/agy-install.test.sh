#!/usr/bin/env bash
# Unit tests for the agy step in install.sh. No network: a local manifest and a fake installer.
# Run: bash paseo-dev/tests/agy-install.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d)"
trap 'rm -rf "${ROOT}"' EXIT
fails=0
case_n=0

# Stands in for Google's installer. It is served over file:// and run from a file, like the real one.
# It takes --dir, records HOME and the XDG dirs, writes agy there, and (like `agy install`) edits
# $HOME/.bashrc, which must be the throwaway HOME and never the real one.
cat > "${ROOT}/fake-install.sh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
dir=""
[ "$1" = "--dir" ] && dir="$2"
printf '%s|%s|%s|%s|%s\n' "${HOME}" "${XDG_CONFIG_HOME:-}" "${XDG_DATA_HOME:-}" "${XDG_STATE_HOME:-}" \
    "${XDG_CACHE_HOME:-}" >> "${CALLS}"
if [ -n "${FAIL:-}" ]; then
    exit 1
fi
echo 'export PATH=x' >> "${HOME}/.bashrc"
mkdir -p "${XDG_CONFIG_HOME}/agy" "${XDG_DATA_HOME}/agy" "${XDG_STATE_HOME}/agy" "${XDG_CACHE_HOME}/agy"
echo changed > "${XDG_CONFIG_HOME}/agy/settings"
if [ -n "${NOBIN:-}" ]; then
    exit 0
fi
printf '#!/bin/sh\necho "%s"\n' "${NEWVER}" > "${dir}/agy"
if [ -z "${NOEXEC:-}" ]; then
    chmod +x "${dir}/agy"
fi
if [ -n "${WRITE_THEN_FAIL:-}" ]; then
    exit 1
fi
FAKE
mkdir -p "${ROOT}/m/manifests"
printf '{\n  "version": "1.2.3",\n  "url": "x",\n  "sha512": "y"\n}\n' > "${ROOT}/m/manifests/linux_amd64.json"
cp "${ROOT}/m/manifests/linux_amd64.json" "${ROOT}/m/manifests/linux_arm64.json"
mkdir -p "${ROOT}/m2/manifests"
sed 's/1\.2\.3/1.5.10/' "${ROOT}/m/manifests/linux_amd64.json" > "${ROOT}/m2/manifests/linux_amd64.json"
mkdir -p "${ROOT}/bad/manifests"
printf '<html>nope</html>\n' > "${ROOT}/bad/manifests/linux_amd64.json"

# run <name> <auto> <machine> <manifest-base> <mode> <seed-or-empty> <installer-url>
#     <want-rc> <want-installer-calls> <want-version-or-empty> <log: substring or "-">
# mode: ok, fail (exit 1 first), nobin (exit 0, no agy), noexec (agy not executable),
#       writefail (agy written, then exit 1), newver:<v> (installer ships version v)
run() {
    local name="$1" auto="$2" machine="$3" base="$4" mode="$5" seed="$6" url="$7"
    local want_rc="$8" want_calls="$9" want_ver="${10}" want_log="${11}"
    local home calls log rc=0 got ver="" keep_ok=1 log_ok=1 leak_ok=1 newver="1.2.3"
    case_n=$((case_n + 1))
    home="${ROOT}/h${case_n}"
    mkdir -p "${home}/.gemini" "${home}/.config/agy" "${home}/.local/share/agy" "${home}/.local/state/agy" \
        "${home}/.cache/agy"
    for d in .config .local/share .local/state .cache; do echo keep > "${home}/${d}/agy/keep"; done
    calls="${home}/calls"
    : > "${calls}"
    log="${home}/log"
    printf 'keep-me\n' > "${home}/.gemini/oauth"
    if [ -n "${seed}" ]; then
        mkdir -p "${home}/.local/bin"
        # shellcheck disable=SC2016
        printf '#!/bin/sh\n[ "${HOME}" = "%s" ] && exit 9\necho "%s"\n' "${home}" "${seed}" > "${home}/.local/bin/agy"
        chmod +x "${home}/.local/bin/agy"
    fi
    unset FAIL NOBIN NOEXEC WRITE_THEN_FAIL
    case "${mode}" in
        fail) export FAIL=1 ;;
        nobin) export NOBIN=1 ;;
        noexec) export NOEXEC=1 ;;
        writefail) export WRITE_THEN_FAIL=1 ;;
        newver:*) newver="${mode#newver:}" ;;
    esac
    PASEO_INSTALL_ONLY=agy \
        HOME="${home}" \
        XDG_CONFIG_HOME="${home}/.config" XDG_DATA_HOME="${home}/.local/share" \
        XDG_STATE_HOME="${home}/.local/state" XDG_CACHE_HOME="${home}/.cache" \
        CALLS="${calls}" \
        NEWVER="${newver}" \
        AGY_INSTALL_URL="${url}" \
        AGY_MANIFEST_BASE_URL="${base}" \
        AGY_UNAME_M="${machine}" \
        bash "${HERE}/../install.sh" latest "${auto}" >"${log}" 2>&1 || rc=$?
    unset FAIL NOBIN NOEXEC WRITE_THEN_FAIL
    # Count of installer runs; each one must have had a HOME other than the real one.
    got="$(wc -l < "${calls}" | tr -d ' ')"
    # Nothing the installer saw (HOME, XDG dirs) may point into the real home.
    if grep -qF "${home}" "${calls}"; then leak_ok=0; fi
    for d in .config .local/share .local/state .cache; do
        [ "$(cat "${home}/${d}/agy/keep")" = keep ] && [ "$(find "${home}/${d}/agy" -type f | wc -l)" = 1 ] || leak_ok=0
    done
    [ -e "${home}/.bashrc" ] && leak_ok=0
    if [ -x "${home}/.local/bin/agy" ]; then
        ver="$("${home}/.local/bin/agy" --version)"
    fi
    [ "$(cat "${home}/.gemini/oauth")" = "keep-me" ] || keep_ok=0
    if [ "${want_log}" = "-" ]; then
        grep -qE 'WARNING|Installing agy|newer than' "${log}" && log_ok=0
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

INST="file://${ROOT}/fake-install.sh"
NOINST="file://${ROOT}/no-such-installer.sh"

run "installs when missing (installer really runs)" true x86_64 "${OK}" ok "" "${INST}" 0 1 "1.2.3" "agy 1.2.3 is installed"
run "skips when current" true x86_64 "${OK}" ok "1.2.3" "${INST}" 0 0 "1.2.3" "-"
run "updates when older" true aarch64 "${OK}" ok "1.0.0" "${INST}" 0 1 "1.2.3" "Installing agy 1.2.3"
run "updates 1.5.9 to 1.5.10 (version sort, not string sort)" true x86_64 "file://${ROOT}/m2" newver:1.5.10 "1.5.9" "${INST}" 0 1 "1.5.10" "Installing agy 1.5.10"
run "does not downgrade a self-updated agy" true x86_64 "${OK}" ok "1.5.31" "${INST}" 0 0 "1.5.31" "is newer than the published 1.2.3"
run "keeps installed when auto_update off" false x86_64 "${MISSING}" ok "1.0.0" "${INST}" 0 0 "1.0.0" "-"
run "installs missing when auto_update off" false x86_64 "${OK}" ok "" "${INST}" 0 1 "1.2.3" "Installing agy 1.2.3"
run "skips unsupported arch" true armv7 "${OK}" ok "" "${INST}" 0 0 "" "agy has no build for armv7"
run "resolve failure keeps the install" true x86_64 "${MISSING}" ok "1.0.0" "${INST}" 0 0 "1.0.0" "could not resolve"
run "resolve failure with nothing installed" true amd64 "${MISSING}" ok "" "${INST}" 0 0 "" "leaving nothing installed"
run "garbage manifest is not a version" true x86_64 "${BAD}" ok "" "${INST}" 0 0 "" "could not resolve"
run "installer exits 1 keeps the old binary" true x86_64 "${OK}" fail "1.0.0" "${INST}" 0 1 "1.0.0" "could not install agy 1.2.3"
run "installer without a binary keeps the old one" true x86_64 "${OK}" nobin "1.0.0" "${INST}" 0 1 "1.0.0" "could not install agy 1.2.3"
run "installer writes agy then exits 1" true x86_64 "${OK}" writefail "1.0.0" "${INST}" 0 1 "1.0.0" "could not install agy 1.2.3"
run "installer writes a non-executable agy" true x86_64 "${OK}" noexec "1.0.0" "${INST}" 0 1 "1.0.0" "could not install agy 1.2.3"
run "installer download fails" true x86_64 "${OK}" ok "1.0.0" "${NOINST}" 0 0 "1.0.0" "could not install agy 1.2.3"
run "installer download fails, nothing installed" true x86_64 "${OK}" ok "" "${NOINST}" 0 0 "" "keeping none"
run "amd64 alias" true AMD64 "${OK}" ok "" "${INST}" 0 1 "1.2.3" "(amd64, installed: none)"
run "arm64 alias" true ARM64 "${OK}" ok "" "${INST}" 0 1 "1.2.3" "(arm64, installed: none)"
# The seeded agy exits 9 when run with the real HOME: the probe must use a throwaway one.
run "probe does not use the real HOME" false x86_64 "${MISSING}" ok "1.0.0" "${INST}" 0 0 "1.0.0" "-"

# A symlink planted at ~/.local/bin/agy is replaced, not written through.
home="${ROOT}/symlink"
mkdir -p "${home}/.local/bin"
echo precious > "${ROOT}/target"
ln -s "${ROOT}/target" "${home}/.local/bin/agy"
PASEO_INSTALL_ONLY=agy HOME="${home}" CALLS="${ROOT}/symcalls" NEWVER=1.2.3 AGY_INSTALL_URL="${INST}" \
    AGY_MANIFEST_BASE_URL="${OK}" AGY_UNAME_M=x86_64 bash "${HERE}/../install.sh" latest true >/dev/null 2>&1
if [ "$(cat "${ROOT}/target")" = precious ] && [ ! -L "${home}/.local/bin/agy" ] \
    && [ "$("${home}/.local/bin/agy" --version)" = "1.2.3" ] && [ -z "$(find "${home}/.local/bin" -name '.agy.new*')" ]; then
    echo "ok   symlink at the target is replaced, no temp files left"
else
    echo "FAIL symlink at the target"
    fails=$((fails + 1))
fi

if [ "${fails}" = 0 ]; then
    echo "all passed"
else
    echo "${fails} failed"
    exit 1
fi
