"""Signed Fleet-API vehicle commands (lock, climate, charging, trunks, ...).

Vehicle commands must be signed with the app's EC private key (the same virtual key the wizard pairs
in step 17). tesla-http-proxy does the signing: we keep one proxy process running on a loopback
port and POST ``/api/1/vehicles/<VIN>/command/<name>`` to it with the user's access token.

The access token needs the ``vehicle_cmds`` scope (and ``vehicle_charging_cmds`` for charging); a
token from before 1.0.44 has neither, so the user logs in again in the wizard once. Tesla answers a
missing scope with 403, which is reported back as the command's result.

A car that is asleep answers 408; we send wake_up, wait for it to come online, and retry once.
"""
import json
import os
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

WAKE_TIMEOUT_SECS = 45


class CommandError(Exception):
    pass


def _json_request(method, url, *, token, body=None, context=None, timeout=30):
    data = json.dumps(body or {}).encode() if method == "POST" else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Authorization": "Bearer " + token,
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=context) as r:
            raw = r.read().decode("utf-8", "replace")
            status = r.status
    except urllib.error.HTTPError as e:
        raw = e.read(4096).decode("utf-8", "replace")
        status = e.code
    try:
        return status, json.loads(raw) if raw else {}
    except ValueError:
        return status, {"raw": raw}


def _post_form(url, fields, timeout=20):
    body = urllib.parse.urlencode(fields).encode()
    req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/x-www-form-urlencoded"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def command_outcome(status, payload):
    """(ok, reason) from a command response. Tesla returns 200 with response.result false and a
    reason for refusals such as 'already on' or 'not supported'."""
    if status == 200:
        resp = (payload or {}).get("response") or {}
        if resp.get("result") is False:
            return False, resp.get("reason") or "refused by the car"
        return True, resp.get("reason") or ""
    err = (payload or {}).get("error") or (payload or {}).get("raw") or ""
    if status == 403:
        return False, f"not allowed (HTTP 403): {err or 'the login is missing the vehicle command scope'}"
    if status == 408:
        return False, "vehicle is asleep or offline"
    return False, f"HTTP {status}: {err}"


class CommandClient:
    """Thread-safe: one command at a time per add-on (commands are rare; this also keeps token
    refreshes from racing each other)."""

    def __init__(self, creds, save_refresh_token, private_key_file, *,
                 proxy_bin="/usr/local/bin/tesla-http-proxy", auth_host="https://auth.tesla.com",
                 request=_json_request, post_form=_post_form, sleep=time.sleep, log=lambda m: print(m, flush=True),
                 note_call=None):
        self.creds = creds                    # () -> (client_id, refresh_token, fleet_host)
        self.save_refresh_token = save_refresh_token
        self.private_key_file = private_key_file
        self.proxy_bin = proxy_bin
        self.auth_host = auth_host
        self.request = request
        self.post_form = post_form
        self.sleep = sleep
        self.log = log
        self.note_call = note_call or (lambda url: None)
        self._lock = threading.Lock()
        self._token = None
        self._token_exp = 0.0
        self._proxy = None                    # (Popen, port, ssl_ctx, tmpdir)

    # --- token ------------------------------------------------------------------------------------
    def _access_token(self):
        if self._token and time.time() < self._token_exp - 300:
            return self._token
        client_id, rt, _host = self.creds()
        if not (client_id and rt):
            raise CommandError("Tesla login is not set up (finish the wizard's login step)")
        tok = self.post_form(self.auth_host + "/oauth2/v3/token",
                             {"grant_type": "refresh_token", "client_id": client_id, "refresh_token": rt})
        new_rt = tok.get("refresh_token")
        if new_rt and new_rt != rt:
            self.save_refresh_token(new_rt)
        at = tok.get("access_token")
        if not at:
            raise CommandError("Tesla did not return an access token")
        self._token = at
        self._token_exp = time.time() + float(tok.get("expires_in") or 3600)
        return at

    # --- signing proxy ----------------------------------------------------------------------------
    def _ensure_proxy(self):
        if self._proxy and self._proxy[0].poll() is None:
            return self._proxy
        self._stop_proxy()
        if not os.path.exists(self.private_key_file):
            raise CommandError("app private key not found (generate the keypair in the wizard)")
        tmpdir = tempfile.mkdtemp(prefix="ft-cmd-proxy-")
        key, cert = os.path.join(tmpdir, "proxy.key"), os.path.join(tmpdir, "proxy.crt")
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                        "-keyout", key, "-out", cert, "-days", "3650", "-nodes",
                        "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1"],
                       check=True, capture_output=True, timeout=15)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        proc = subprocess.Popen([self.proxy_bin, "-key-file", self.private_key_file, "-cert", cert,
                                 "-tls-key", key, "-port", str(port), "-host", "localhost"],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 10
        while time.time() < deadline:
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                    break
            except OSError:
                time.sleep(0.1)
        else:
            proc.terminate()
            shutil.rmtree(tmpdir, ignore_errors=True)
            raise CommandError("command signing proxy did not start")
        ctx = ssl.create_default_context()
        ctx.load_verify_locations(cert)
        self._proxy = (proc, port, ctx, tmpdir)
        return self._proxy

    def _stop_proxy(self):
        if self._proxy:
            proc, _port, _ctx, tmpdir = self._proxy
            try:
                proc.terminate()
            except Exception:
                pass
            shutil.rmtree(tmpdir, ignore_errors=True)
        self._proxy = None

    # --- calls ------------------------------------------------------------------------------------
    def _signed(self, vin, name, body):
        _proc, port, ctx, _tmp = self._ensure_proxy()
        url = f"https://127.0.0.1:{port}/api/1/vehicles/{vin}/command/{name}"
        self.note_call(url)
        return self.request("POST", url, token=self._access_token(), body=body, context=ctx)

    def _wake(self, vin):
        _cid, _rt, host = self.creds()
        url = f"{host}/api/1/vehicles/{vin}/wake_up"
        self.note_call(url)
        status, payload = self.request("POST", url, token=self._access_token())
        if status != 200:
            return False, f"wake_up failed: HTTP {status}"
        deadline = time.time() + WAKE_TIMEOUT_SECS
        while time.time() < deadline:
            state = ((payload or {}).get("response") or {}).get("state")
            if state == "online":
                return True, ""
            self.sleep(3)
            url = f"{host}/api/1/vehicles/{vin}"
            self.note_call(url)
            status, payload = self.request("GET", url, token=self._access_token())
        return False, "the car did not wake up in time"

    def wake(self, vin):
        with self._lock:
            try:
                return self._wake(vin)
            except CommandError as exc:
                return False, str(exc)
            except Exception as exc:
                return False, f"error: {exc}"

    def execute(self, vin, name, body=None):
        """Run one signed command, waking the car once if it is asleep. Returns (ok, reason)."""
        with self._lock:
            try:
                status, payload = self._signed(vin, name, body or {})
                if status == 401:                       # token revoked or expired early
                    self._token = None
                    status, payload = self._signed(vin, name, body or {})
                if status == 408:
                    woke, why = self._wake(vin)
                    if not woke:
                        return False, why
                    status, payload = self._signed(vin, name, body or {})
                ok, reason = command_outcome(status, payload)
                self.log(f"[commands] {name} for {vin[-6:]}: {'ok' if ok else 'failed'} {reason}".rstrip())
                return ok, reason
            except CommandError as exc:
                return False, str(exc)
            except Exception as exc:
                self._stop_proxy()
                return False, f"error: {exc}"
