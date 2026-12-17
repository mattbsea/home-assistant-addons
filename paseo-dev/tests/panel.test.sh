#!/usr/bin/env bash
# Tests for the sidebar panel (ingress/server.js): it serves while a build runs, shows progress and
# refreshes itself, and frames external_url only once the daemon answers. Needs node and curl.
# Run: bash paseo-dev/tests/panel.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d)"
PIDS=()
cleanup() { kill "${PIDS[@]}" 2>/dev/null; rm -rf "${ROOT}"; }
trap cleanup EXIT
fails=0
PORT=18099
DPORT=18768
OUT=""
check() { # check <name> <condition-exit-status>
    if [ "$2" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1"; echo "${OUT}" | sed 's/^/     | /'; fails=$((fails + 1)); fi
}
has() { grep -qF -- "$1" <<<"${OUT}"; }
get() { OUT="$(curl -fsS --max-time 5 "http://127.0.0.1:${PORT}/${1:-}" 2>&1)"; }

export PASEO_DEV_ROOT="${ROOT}" PASEO_PANEL_PORT="${PORT}" PASEO_DAEMON_PORT="${DPORT}" PASEO_EXTERNAL_URL="https://paseo.example.test" PASEO_PASSWORD=pw
node "${HERE}/../ingress/server.js" >/dev/null 2>&1 &
PIDS+=($!)
for _ in $(seq 1 25); do curl -fs -o /dev/null "http://127.0.0.1:${PORT}/" && break; sleep 0.2; done

get
check "no status.json yet: the panel answers and refreshes" "$(has "no build status yet" && has 'http-equiv="refresh"'; echo $?)"

cat > "${ROOT}/status.json" <<'JSON'
{"state":"building","error":"","requested":{"repo":"https://github.com/example/paseo","ref":"feat","commit":"0123456789abcdef0123456789abcdef01234567","startedAt":"2026-01-01T00:00:00Z"},"running":{"repo":"","ref":"","commit":"","builtAt":"","paseoVersion":""}}
JSON
{ for i in $(seq 1 30); do echo "line $i"; done; printf '\033[31mred <b>x</b>\033[0m\n'; } > "${ROOT}/last-build.log"
get
check "building: shows the target, a log tail (last lines only, escaped) and refreshes" "$(has "0123456789ab" && has "line 30" && has "red &lt;b&gt;x&lt;/b&gt;" && ! has "line 5<" && ! has $'\033' && has 'http-equiv="refresh"'; echo $?)"
check "building: the daemon is not framed while it is down" "$(! has "<iframe" && has "not answering yet"; echo $?)"
get status.json
check "status.json is served as JSON" "$(jq -e '.state == "building"' <<<"${OUT}" >/dev/null; echo $?)"

# A fake daemon: once it answers /api/health, the panel frames it and stops refreshing.
node -e 'require("http").createServer((q,r)=>{r.end("ok")}).listen(+process.argv[1],"127.0.0.1")' "${DPORT}" &
PIDS+=($!)
sleep 0.5
jq '.state = "ok" | .running = {repo:"https://github.com/example/paseo",ref:"feat",commit:"0123456789abcdef0123456789abcdef01234567",builtAt:"x",paseoVersion:"1"}' "${ROOT}/status.json" > "${ROOT}/s.new" && mv "${ROOT}/s.new" "${ROOT}/status.json"
get
check "ready and daemon up: the web UI is framed and the page no longer refreshes" "$(has "<iframe" && ! has 'http-equiv="refresh"'; echo $?)"

jq '.state = "failed" | .error = "the build <failed>"' "${ROOT}/status.json" > "${ROOT}/s.new" && mv "${ROOT}/s.new" "${ROOT}/status.json"
get
check "failed: the problem is shown (escaped)" "$(has "the build &lt;failed&gt;"; echo $?)"

if [ "${fails}" -eq 0 ]; then echo "all passed"; else echo "${fails} failed"; exit 1; fi
