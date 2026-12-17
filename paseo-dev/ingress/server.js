// Home Assistant sidebar (ingress) panel for Paseo Dev.
//
// Adapted from the production paseo add-on's panel. Same constraint: Paseo's web app uses absolute
// paths and cannot run under HA's /api/hassio_ingress/<token>/ prefix, so the panel can only frame
// an external address (PASEO_EXTERNAL_URL). This one also shows what build is running, read from
// /data/paseo-dev/status.json (written by build-fork.sh): repo, ref, commit, state and the last
// build error. It is reachable only through HA ingress (authenticated HA admins), who can read the
// password anyway, so the password goes into the setup-page link the same way as in production.
"use strict";

const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");

// 8099 is what config.yaml declares as ingress_port; the override is only for running it on a dev host.
const PORT = Number(process.env.PASEO_PANEL_PORT) || 8099;
const DAEMON_PORT = Number(process.env.PASEO_DAEMON_PORT) || 6768;
const DEV_ROOT = process.env.PASEO_DEV_ROOT || "/data/paseo-dev";
// Supervisor's ingress proxy is the only client this port should serve.
const INGRESS_PEER = "172.30.32.2";

function escapeHtml(value) {
  return String(value).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

function readStatus() {
  try {
    return JSON.parse(fs.readFileSync(path.join(DEV_ROOT, "status.json"), "utf8"));
  } catch {
    return null;
  }
}

// While a build runs the page reloads itself, so the progress is live.
const REFRESH_SECONDS = 5;
const LOG_TAIL_LINES = 20;

// The last lines of the build log, safe to show: control characters and ANSI escapes removed, long
// lines cut. Escaped by the caller.
function readLogTail() {
  try {
    const raw = fs.readFileSync(path.join(DEV_ROOT, "last-build.log"), "utf8").slice(-16384);
    return raw
      .replace(/\u001b\[[0-9;?]*[ -\/]*[@-~]/g, "")
      .split(/\r\n|\r|\n/)
      .map((line) => line.replace(/[\u0000-\u001f\u007f]/g, "").slice(0, 300))
      .filter((line) => line.trim() !== "")
      .slice(-LOG_TAIL_LINES)
      .join("\n");
  } catch {
    return "";
  }
}

// Is the daemon answering? Only then is it framed, so the panel never shows a broken iframe.
function daemonUp() {
  return new Promise((resolve) => {
    const req = http.get({ host: "127.0.0.1", port: DAEMON_PORT, path: "/api/health", timeout: 1500 }, (res) => {
      res.resume();
      resolve(res.statusCode >= 200 && res.statusCode < 500);
    });
    req.on("timeout", () => req.destroy());
    req.on("error", () => resolve(false));
  });
}

function externalUrl() {
  const raw = (process.env.PASEO_EXTERNAL_URL || "").trim();
  if (!raw) return null;
  try {
    const url = new URL(raw);
    return url.protocol === "https:" || url.protocol === "http:" ? url : null;
  } catch {
    return null;
  }
}

// The daemon's own address for this request: the host the browser used to reach Home Assistant, on
// the daemon port. Only used for a link; HA over HTTPS may block framing it (mixed content).
function directUrl(req) {
  const hostHeader = String(req.headers["x-forwarded-host"] || req.headers.host || "").split(",")[0].trim();
  const hostname = hostHeader.replace(/:\d+$/, "").replace(/^\[|\]$/g, "");
  if (!/^[A-Za-z0-9.-]+$/.test(hostname) && !/^[0-9a-fA-F:]+$/.test(hostname)) return null;
  const host = hostname.includes(":") ? `[${hostname}]` : hostname;
  return new URL(`http://${host}:${DAEMON_PORT}/`);
}

function setupUrl(base) {
  const password = process.env.PASEO_PASSWORD || "";
  const target = new URL("paseo-setup.html", base);
  if (password) {
    target.hash = new URLSearchParams({ password }).toString();
  }
  return target.toString();
}

function commitLink(repo, commit) {
  const match = /^https:\/\/github\.com\/[^/]+\/[^/]+?(?:\.git)?\/?$/.exec(repo || "");
  if (!match || !commit) return escapeHtml(commit || "");
  const base = repo.replace(/\.git\/?$/, "").replace(/\/$/, "");
  return `<a href="${escapeHtml(`${base}/commit/${commit}`)}" target="_blank" rel="noopener">${escapeHtml(commit)}</a>`;
}

function statusHtml(status) {
  if (!status) {
    return `<p class="hint">Starting: no build status yet. This page refreshes by itself; see the add-on Log.</p>`;
  }
  const running = status.running || {};
  const requested = status.requested || {};
  const rows = [
    ["State", status.state],
    ["Repository", running.repo || requested.repo],
    ["Ref", running.ref || requested.ref],
    ["Commit", running.commit ? commitLink(running.repo, running.commit) : "(none built)"],
    ["Paseo version", running.paseoVersion || ""],
    ["Built", running.builtAt || ""],
  ];
  const wanted = status.state === "building" ? requested : null;
  if (wanted) {
    rows.splice(1, 0, ["Building", [wanted.repo, wanted.ref, wanted.commit ? wanted.commit.slice(0, 12) : ""].filter(Boolean).join(" @ ")]);
    if (wanted.startedAt) rows.push(["Started", wanted.startedAt]);
  }
  let html = "<table>" + rows
    .map(([k, v]) => `<tr><th>${escapeHtml(k)}</th><td>${k === "Commit" ? v : escapeHtml(v || "")}</td></tr>`)
    .join("") + "</table>";
  if (status.error) {
    html += `<p class="warn">Last build problem: ${escapeHtml(status.error)}</p>`;
    if (requested.ref && (requested.ref !== running.ref || requested.repo !== running.repo)) {
      html += `<p class="warn">Requested ${escapeHtml(requested.repo)} @ ${escapeHtml(requested.ref)}, still running the build above.</p>`;
    }
  }
  if (status.state === "building") {
    html += `<p class="hint">Building from source: a first build takes 10-20 minutes. The web UI appears here when it is ready.</p>`;
    const tail = readLogTail();
    if (tail) html += `<pre>${escapeHtml(tail)}</pre>`;
  }
  return html;
}

async function page(req) {
  const status = readStatus();
  const up = await daemonUp();
  // Refresh while there is nothing to frame yet (starting, building, or the daemon coming up).
  const refresh = !up && (!status || status.state === "building" || status.state === "ok" || status.state === "failed");
  const external = externalUrl();
  const direct = directUrl(req);
  const links = [];
  if (external) links.push(`<a href="${escapeHtml(setupUrl(external))}" target="_blank" rel="noopener">Open ${escapeHtml(external.host)} &#8599;</a>`);
  if (direct) links.push(`<a href="${escapeHtml(setupUrl(direct))}" target="_blank" rel="noopener">Open ${escapeHtml(direct.host)} (direct, no HTTPS) &#8599;</a>`);
  const frame = external && !up
    ? `<p class="hint">The Paseo daemon is not answering yet; the web UI is framed here once it is.</p>`
    : external
    ? `<iframe src="${escapeHtml(setupUrl(external))}" allow="clipboard-read; clipboard-write; microphone; fullscreen" title="Paseo Dev"></iframe>`
    : `<p class="hint">Set the <code>external_url</code> option to frame the web UI here. Without it, use the link above.</p>`;
  return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Paseo Dev</title>
${refresh ? `<meta http-equiv="refresh" content="${REFRESH_SECONDS}">` : ""}
<style>
  html, body { margin: 0; height: 100%; background: #0b0b0c; color: #ddd; font: 14px/1.4 sans-serif; }
  body { display: flex; flex-direction: column; }
  header { padding: 10px 14px; border-bottom: 1px solid #2a2a2c; }
  h1 { font-size: 15px; margin: 0 0 6px; }
  table { border-collapse: collapse; }
  th { text-align: left; color: #999; font-weight: normal; padding: 1px 12px 1px 0; }
  td { font-family: monospace; word-break: break-all; }
  a { color: #8ab4f8; }
  .links a { margin-right: 14px; }
  .warn { color: #f2b8b5; margin: 6px 0 0; }
  pre { margin: 8px 0 0; max-height: 40vh; overflow: auto; background: #151517; padding: 8px; font-size: 12px; white-space: pre-wrap; word-break: break-all; }
  .hint { color: #999; padding: 14px; }
  iframe { border: 0; width: 100%; flex: 1; display: block; }
</style>
</head>
<body>
<header>
<h1>Paseo Dev (experimental build of your fork)</h1>
${statusHtml(status)}
<p class="links">${links.join("") || ""}</p>
</header>
${frame}
</body>
</html>`;
}

const server = http.createServer(async (req, res) => {
  const peer = (req.socket.remoteAddress || "").replace(/^::ffff:/, "");
  if (peer !== INGRESS_PEER && peer !== "127.0.0.1") {
    res.writeHead(403, { "Content-Type": "text/plain" });
    res.end("Forbidden\n");
    return;
  }
  const pathname = new URL(req.url || "/", "http://x").pathname;
  if (pathname.endsWith("/status.json")) {
    const status = readStatus();
    res.writeHead(status ? 200 : 404, { "Content-Type": "application/json", "Cache-Control": "no-store" });
    res.end(JSON.stringify(status || {}) + "\n");
    return;
  }
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
  try {
    res.end(await page(req));
  } catch (err) {
    console.error(`[paseo-dev] sidebar panel error: ${err && err.message}`);
    res.end("<!doctype html><p>Paseo Dev panel error; see the add-on Log.</p>");
  }
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`[paseo-dev] sidebar panel listening on :${PORT}`);
});
