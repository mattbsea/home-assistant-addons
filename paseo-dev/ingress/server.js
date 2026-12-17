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
const DAEMON_PORT = 6768;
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
    return `<p class="warn">No build status yet: the add-on has not finished its first start. See the add-on Log.</p>`;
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
  let html = "<table>" + rows
    .map(([k, v]) => `<tr><th>${escapeHtml(k)}</th><td>${k === "Commit" ? v : escapeHtml(v || "")}</td></tr>`)
    .join("") + "</table>";
  if (status.error) {
    html += `<p class="warn">Last build problem: ${escapeHtml(status.error)}</p>`;
    if (requested.ref && (requested.ref !== running.ref || requested.repo !== running.repo)) {
      html += `<p class="warn">Requested ${escapeHtml(requested.repo)} @ ${escapeHtml(requested.ref)}, still running the build above.</p>`;
    }
  }
  return html;
}

function page(req) {
  const status = readStatus();
  const external = externalUrl();
  const direct = directUrl(req);
  const links = [];
  if (external) links.push(`<a href="${escapeHtml(setupUrl(external))}" target="_blank" rel="noopener">Open ${escapeHtml(external.host)} &#8599;</a>`);
  if (direct) links.push(`<a href="${escapeHtml(setupUrl(direct))}" target="_blank" rel="noopener">Open ${escapeHtml(direct.host)} (direct, no HTTPS) &#8599;</a>`);
  const frame = external
    ? `<iframe src="${escapeHtml(setupUrl(external))}" allow="clipboard-read; clipboard-write; microphone; fullscreen" title="Paseo Dev"></iframe>`
    : `<p class="hint">Set the <code>external_url</code> option to frame the web UI here. Without it, use the link above.</p>`;
  return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Paseo Dev</title>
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

const server = http.createServer((req, res) => {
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
  res.end(page(req));
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`[paseo-dev] sidebar panel listening on :${PORT}`);
});
