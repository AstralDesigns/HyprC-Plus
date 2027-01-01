#!/usr/bin/env python3
# ═══════════════════════════════════════════════════════════════════════════
#  agent_loopback_server.py — Quickshell port of the GJS launcher's
#  createAgentLoopbackServer() + agent bridge (app-launcher.js). Serves the
#  built agent-app (Vite/React) bundle over a private loopback origin so the
#  launcher's own-session WebEngineView can host it like a browser tab, and
#  re-implements the WebKit "host" half of the agent bridge in plain HTTP so
#  QtWebEngine (which has no window.webkit.messageHandlers) can use it.
#
#  Mirrors the GJS libsoup server contract:
#    • COOP/COEP/CORP headers on every response (SharedArrayBuffer /
#      pthread-enabled wllama WASM builds require a cross-origin-isolated
#      context).
#    • /_media_file/<abs-path> range-streaming route (local images/audio/video).
#    • Vite SPA fallback to index.html for extension-less routes; real asset
#      misses stay 404 so diagnostics aren't masked.
#    • Traversal rejection before joining paths.
#
#  Bridge contract (identical to the React app's WebKit build):
#    app → host : window.webkit.messageHandlers.agent.postMessage(JSON)
#    host → app : window.__hyprcandy_agent_dispatch(obj)
#  QtWebEngine cannot provide the WebKit handler, so index.html is served
#  with a small document-start shim that reroutes postMessage to POST
#  /bridge and feeds the JSON reply back through __hyprcandy_agent_dispatch.
#  All privileged work (secrets, runtime proxy, theming) happens here — the
#  React app never talks to :17900 directly, which would break COEP.
#
#  Safe to spawn more than once: if the port is already bound (e.g. a warm
#  instance or the GJS launcher), this exits quietly instead of crashing.
#
#  Env:
#    HC_AGENT_DIST   dist root (default: ~/.hyprcandy/.../agent-app/dist)
#    HC_AGENT_PORT   loopback port (default: 17842)
#    HC_RUNTIME_URL  Python runtime base (default: http://127.0.0.1:17900)
# ═══════════════════════════════════════════════════════════════════════════
import os
import re
import sys
import json
import time
import base64
import shutil
import tempfile
import threading
import secrets
import subprocess
import mimetypes
import datetime as _dt
import urllib.request
import urllib.error
import pty
import termios
import fcntl
import struct
import signal
import select
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, quote, urlparse, parse_qs


def _shq(s):
    # POSIX single-quote escaping (GLib.shell_quote parity) for exec_command cwd.
    return "'" + str(s).replace("'", "'\\''") + "'"

HOME = os.path.expanduser("~")
DIST = os.path.expanduser(os.environ.get(
    "HC_AGENT_DIST", "~/.hyprcandy/GJS/hyprcandydock/agent-app/dist"))
HOST = "127.0.0.1"
PORT = int(os.environ.get("HC_AGENT_PORT", "17842"))
RUNTIME_URL = os.environ.get("HC_RUNTIME_URL", "http://127.0.0.1:17900")

# Cached sudo credentials for authenticated operations across the session
CACHED_SUDO_PASSWORD = None

# ── Bridge access control ──────────────────────────────────────────────────
# The /bridge endpoint dispatches privileged host actions (exec_command,
# read/write_file, secret_lookup, the runtime proxy). It binds loopback only,
# but with no origin/host check any local process -- or any web page that
# DNS-rebinds its own hostname to 127.0.0.1 -- could call them. Two gates
# close that:
#   • Host + Origin/Referer must be the loopback origin of THIS server, and
#   • every /bridge POST must carry the per-session token that is injected
#     into the served SPA (foreign processes can't read it, and a rebinding
#     page fails the Host check before the token is even considered).
BRIDGE_TOKEN = secrets.token_hex(32)
_ALLOWED_HOSTS = {
    "127.0.0.1:%d" % PORT, "localhost:%d" % PORT, "[::1]:%d" % PORT,
}
_ALLOWED_ORIGINS = {
    "http://127.0.0.1:%d" % PORT, "http://localhost:%d" % PORT,
    "http://[::1]:%d" % PORT,
}
_RUNTIME_U = urlparse(RUNTIME_URL)
_RUNTIME_HOSTS = {"127.0.0.1", "localhost", "::1", _RUNTIME_U.hostname}
_RUNTIME_PORT = _RUNTIME_U.port or 17900

# ── PTY session store ──────────────────────────────────────────────────────
_pty_sessions = {}
_pty_lock = threading.Lock()

DEFAULT_PROJECT_ROOT = os.path.join(
    HOME, ".hyprcandy", "GJS", "hyprcandydock")
COLORS_CSS = os.path.join(HOME, ".config", "gtk-4.0", "colors.css")
# Wallust regenerates this alongside colors.css on wallpaper changes; matugen
# only drives colors.css, so without reading this file the injected
# --wallust-* tokens stayed frozen at their static theme.css fallbacks.
COLORS_WALLUST_CSS = os.path.join(HOME, ".config", "gtk-4.0",
                                  "colors-wallust.css")
# Durable agent-store blob (provider/model/sessions). The app mirrors its
# localStorage payload here through the store_persist bridge action and
# rehydrates from it at bootstrap, so a hard kill can no longer reset the
# workspace to the openrouter/free default.
AGENT_STORE_PATH = os.path.join(HOME, ".local", "share", "hyprcandy",
                                "agent-state.json")
# libsecret attributes the GJS launcher writes keys under. We don't pass
# xdg:schema on lookup so items stored by either side are found.
SECRET_SCHEMA = "org.hyprcandy.LauncherCredentials"
SECRET_DEFAULT_SERVICE = "hyprcandy_byok"

mimetypes.add_type("application/wasm", ".wasm")
mimetypes.add_type("text/javascript", ".js")
mimetypes.add_type("text/javascript", ".mjs")
mimetypes.add_type("application/manifest+json", ".webmanifest")

# ── Document-start bridge shim (injected before the React bundle) ──────────
BRIDGE_SHIM = """<script>
(function () {
  "use strict";
  function dispatch(obj) {
    if (typeof window.__hyprcandy_agent_dispatch === "function") {
      try { window.__hyprcandy_agent_dispatch(obj); } catch (e) {}
    }
  }
  function dispatchWhenReady(obj, tries) {
    tries = tries || 0;
    if (typeof window.__hyprcandy_agent_dispatch === "function") { dispatch(obj); }
    else if (tries < 100) { setTimeout(function () { dispatchWhenReady(obj, tries + 1); }, 50); }
  }
  function post(raw) {
    // Echo a transport failure back against the request id so the bridge
    // rejects immediately instead of stranding the entry in pendingRequests
    // until its 30s timeout (silent-swallow used to freeze search/file
    // actions whenever a fetch was aborted -- e.g. the view suspending while
    // hidden, or the server being momentarily down).
    var id = null;
    try { id = JSON.parse(raw).id || null; } catch (e) {}
    function fail() { if (id) dispatch({ id: id, error: 'bridge transport failed' }); }
    try {
      fetch('/bridge', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json',
                   'X-HC-Bridge': (window.__HC_BRIDGE_TOKEN || '') },
        body: String(raw)
      }).then(function (r) {
        if (!r.ok) { fail(); return; }
        return r.json().then(function (obj) { if (obj) dispatch(obj); });
      }).catch(function () { fail(); });
    } catch (e) { fail(); }
  }
  window.webkit = window.webkit || {};
  window.webkit.messageHandlers = window.webkit.messageHandlers || {};
  window.webkit.messageHandlers.agent = { postMessage: post };
  // Cold start: pull theme + runtime config the same way _agentInjectTheme
  // pushed them under WebKit, and rehydrate via __hyprcandy_agent_dispatch.
  // store_state is the durable JSON blob the app mirrors to disk via the
  // store_persist action — the authoritative hydrate source (localStorage is
  // only a cache; Chromium does not flush it on a hard kill).
  fetch('/bridge', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json',
               'X-HC-Bridge': (window.__HC_BRIDGE_TOKEN || '') },
    body: JSON.stringify({ action: 'bootstrap' })
  }).then(function (r) { return r.json(); })
    .then(function (o) {
      if (!o) return;
      if (o.store_state) dispatchWhenReady({ type: 'store_state', payload: o.store_state }, 0);
      if (o.theme) dispatchWhenReady({ type: 'theme_update', payload: o.theme }, 0);
      if (o.runtime_config) dispatchWhenReady({ type: 'runtime_config', payload: o.runtime_config }, 0);
    })
    .catch(function () {});
})();
</script>
"""


def guess(path):
    return mimetypes.guess_type(path)[0] or "application/octet-stream"


def read_theme_map():
    """Parse gtk-4.0/colors.css @define-color entries (GJS parity)."""
    out = {}
    try:
        with open(COLORS_CSS, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
        for name, val in re.findall(
                r"@define-color\s+([a-zA-Z0-9_-]+)\s+([^;]+);", text):
            out[name] = val.strip()
    except Exception:  # noqa: BLE001
        pass
    # Wallust palette lives in a separate file and is prefixed so applyTheme
    # maps each entry to --wallust-<name> (bridge.ts wallust_ branch). Without
    # this the file was never shipped and --wallust-* never hot-reloaded.
    try:
        with open(COLORS_WALLUST_CSS, "r", encoding="utf-8",
                  errors="replace") as f:
            wtext = f.read()
        for name, val in re.findall(
                r"@define-color\s+([a-zA-Z0-9_-]+)\s+([^;]+);", wtext):
            out["wallust_" + name] = val.strip()
    except Exception:  # noqa: BLE001
        pass
    return out


def _secret_args(payload):
    svc = str(payload.get("service") or SECRET_DEFAULT_SERVICE)
    acct = str(payload.get("account") or "")
    args = ["service", svc]
    if acct:
        args += ["account", acct]
    return svc, acct, args


# ── Bridge action handlers (return the object to send back) ────────────────
def handle_runtime_request(id_, payload):
    url = payload.get("url") or (RUNTIME_URL + "/health")
    # SSRF/exfil guard: this proxy must only ever reach the local Python
    # runtime. Pin the target to a loopback host on the runtime port so a
    # crafted url can't be used to POST app data to an arbitrary host.
    tgt = urlparse(url)
    if tgt.scheme not in ("http", "https") or tgt.hostname not in _RUNTIME_HOSTS \
            or (tgt.port not in (None, _RUNTIME_PORT)):
        return {"id": id_, "type": "response",
                "error": "runtime_request blocked: non-loopback target"}
    method = (payload.get("method") or "POST").upper()
    body = None if method == "GET" else json.dumps(
        payload.get("payload") or {}).encode("utf-8")
    req = urllib.request.Request(url, data=body, method=method)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=220) as resp:
            text = resp.read().decode("utf-8", "replace")
            try:
                parsed = json.loads(text)
            except Exception:  # noqa: BLE001
                parsed = {"text": text}
            return {"id": id_, "type": "response", "payload": parsed}
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", "replace") if err.fp else ""
        return {"id": id_, "type": "response",
                "error": "Runtime HTTP %s: %s" % (err.code, raw[:200])}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response",
                "error": "Runtime request error: %s" % err}


def handle_secret_store(id_, payload):
    svc, acct, args = _secret_args(payload)
    secret = str(payload.get("secret") or "")
    label = "HyprCandy: %s (%s)" % (svc, acct)
    cmd = ["secret-tool", "store", "--label=" + label] + args
    try:
        p = subprocess.run(cmd, input=secret.encode("utf-8"), timeout=15)
        return {"id": id_, "type": "response", "payload": {"ok": p.returncode == 0}}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_secret_lookup(id_, payload):
    _svc, _acct, args = _secret_args(payload)
    try:
        p = subprocess.run(["secret-tool", "lookup"] + args,
                           capture_output=True, timeout=15)
        if p.returncode == 0 and p.stdout:
            secret = p.stdout.decode("utf-8", "replace").strip("\r\n")
            return {"id": id_, "type": "response", "payload": {"secret": secret or None}}
        return {"id": id_, "type": "response", "payload": {"secret": None}}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_secret_clear(id_, payload):
    _svc, _acct, args = _secret_args(payload)
    try:
        p = subprocess.run(["secret-tool", "clear"] + args, timeout=15)
        return {"id": id_, "type": "response", "payload": {"ok": p.returncode == 0}}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_web_search(id_, payload):
    query = payload.get("query") or ""
    url = "http://127.0.0.1:8080/search?q=%s&format=json" % quote(query)
    try:
        with urllib.request.urlopen(url, timeout=10) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
            return {"id": id_, "type": "response", "payload": data.get("results") or []}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_searxng_status(id_, _payload):
    try:
        with urllib.request.urlopen("http://127.0.0.1:8080/", timeout=3) as resp:
            running = 200 <= resp.status < 400
    except Exception:  # noqa: BLE001
        running = False
    return {"id": id_, "type": "response", "payload": {"running": running}}


def handle_open_external(id_, payload):
    url = str(payload.get("url") or "")
    if url.startswith("http://") or url.startswith("https://"):
        try:
            subprocess.Popen(["xdg-open", url])
        except Exception:  # noqa: BLE001
            pass
    return {"id": id_, "type": "response", "payload": {"ok": True}}


def handle_searxng_start(id_, _payload):
    # Best-effort docker start of the local SearXNG stack (GJS parity).
    try:
        subprocess.run(["docker", "compose", "-f",
                        os.path.join(HOME, ".config", "searxng", "docker-compose.yml"),
                        "up", "-d"], capture_output=True, timeout=30)
    except Exception:  # noqa: BLE001
        try:
            subprocess.run(["docker", "start", "searxng"], capture_output=True, timeout=15)
        except Exception:  # noqa: BLE001
            pass
    return {"id": id_, "type": "response", "payload": {"success": True}}


# ── File / project navigation (GJS _agentHandleMessage parity) ─────────────
def handle_list_directory(id_, payload):
    global CACHED_SUDO_PASSWORD
    dir_path = payload.get("path") or HOME
    password = payload.get("password") or CACHED_SUDO_PASSWORD

    # If no explicit password was supplied, try standard unprivileged scandir first
    if not payload.get("password"):
        try:
            items = []
            with os.scandir(dir_path) as it:
                for entry in it:
                    try:
                        is_dir = entry.is_dir()
                        size = 0 if is_dir else entry.stat().st_size
                    except OSError:
                        is_dir = entry.is_dir(follow_symlinks=False)
                        size = 0
                    items.append({"name": entry.name, "isDir": bool(is_dir), "size": int(size)})
            items.sort(key=lambda x: (not x["isDir"], x["name"].lower()))
            return {"id": id_, "type": "response", "payload": items}
        except PermissionError:
            if not password:
                return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}
        except Exception as err:  # noqa: BLE001
            return {"id": id_, "type": "response", "error": str(err)}

    # If password is provided or cached from prior sudo authentication, list via sudo
    if password:
        code = (
            "import os, json\n"
            "items = []\n"
            f"with os.scandir({repr(dir_path)}) as it:\n"
            "    for entry in it:\n"
            "        try:\n"
            "            is_dir = entry.is_dir()\n"
            "            size = 0 if is_dir else entry.stat().st_size\n"
            "        except OSError:\n"
            "            is_dir = entry.is_dir(follow_symlinks=False)\n"
            "            size = 0\n"
            "        items.append({'name': entry.name, 'isDir': bool(is_dir), 'size': int(size)})\n"
            "items.sort(key=lambda x: (not x['isDir'], x['name'].lower()))\n"
            "print(json.dumps(items))\n"
        )
        proc = subprocess.run(
            ["sudo", "-S", "-k", "python3", "-c", code],
            input=password + "\n",
            capture_output=True,
            text=True,
            timeout=15,
        )
        if proc.returncode != 0:
            err = proc.stderr.strip()
            lower_err = err.lower()
            if any(x in lower_err for x in ["incorrect password", "sorry, try again", "1 incorrect password attempt", "no password was provided"]):
                return {"id": id_, "type": "response", "error": "Incorrect password. Please try again."}
            return {"id": id_, "type": "response", "error": err or "Authentication failed"}
        CACHED_SUDO_PASSWORD = password
        try:
            items = json.loads(proc.stdout)
            return {"id": id_, "type": "response", "payload": items}
        except Exception as err:  # noqa: BLE001
            return {"id": id_, "type": "response", "error": str(err)}

    return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}


def handle_read_file(id_, payload):
    global CACHED_SUDO_PASSWORD
    path = payload.get("path")
    password = payload.get("password") or CACHED_SUDO_PASSWORD
    try:
        text = None
        if not payload.get("password"):
            try:
                with open(path, "r", encoding="utf-8", errors="replace") as f:
                    text = f.read()
            except PermissionError:
                if not password:
                    return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}
            except Exception as err:  # noqa: BLE001
                return {"id": id_, "type": "response", "error": str(err)}

        if text is None:
            if not password:
                return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}
            proc = subprocess.run(
                ["sudo", "-S", "-k", "cat", path],
                input=password + "\n",
                capture_output=True,
                text=True,
                timeout=15,
            )
            if proc.returncode != 0:
                err = proc.stderr.strip()
                lower_err = err.lower()
                if any(x in lower_err for x in ["incorrect password", "sorry, try again", "1 incorrect password attempt", "no password was provided"]):
                    return {"id": id_, "type": "response", "error": "Incorrect password. Please try again."}
                return {"id": id_, "type": "response", "error": err or "Authentication failed"}
            CACHED_SUDO_PASSWORD = password
            text = proc.stdout

        offset = int(payload.get("offset") or 0)
        limit = int(payload.get("limit") or 0)
        if offset > 0 or limit > 0:
            lines = text.split("\n")
            start = offset - 1 if offset > 0 else 0
            end = start + limit if limit > 0 else len(lines)
            text = "\n".join(lines[start:end])
        return {"id": id_, "type": "response", "payload": text}
    except PermissionError:
        return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_write_file(id_, payload):
    global CACHED_SUDO_PASSWORD
    path = payload.get("path")
    content = payload.get("content")
    password = payload.get("password") or CACHED_SUDO_PASSWORD
    if not path or not isinstance(content, str):
        return {"id": id_, "type": "response",
                "error": "write_file requires a path and string content"}
    try:
        if password:
            with tempfile.NamedTemporaryFile("w", encoding="utf-8", delete=False) as tf:
                tf.write(content)
                tf_path = tf.name
            try:
                proc = subprocess.run(
                    ["sudo", "-S", "-k", "cp", tf_path, path],
                    input=password + "\n",
                    capture_output=True,
                    text=True,
                    timeout=15,
                )
                if proc.returncode != 0:
                    err = proc.stderr.strip()
                    lower_err = err.lower()
                    if any(x in lower_err for x in ["incorrect password", "sorry, try again", "1 incorrect password attempt", "no password was provided"]):
                        return {"id": id_, "type": "response", "error": "Incorrect password. Please try again."}
                    return {"id": id_, "type": "response", "error": err or "Write failed"}
                CACHED_SUDO_PASSWORD = password
                return {"id": id_, "type": "response", "payload": {"success": True}}
            finally:
                if os.path.exists(tf_path):
                    os.unlink(tf_path)
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
        return {"id": id_, "type": "response", "payload": {"success": True}}
    except PermissionError:
        return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_write_file_b64(id_, payload):
    """Write raw bytes (base64-encoded) to a path. Used for binary office
    exports (.docx/.xlsx/.pptx/.pdf) so Save updates the on-system file in
    place instead of relying on a browser download. Mirrors handle_write_file's
    sudo/temp-file and normal-write branches."""
    global CACHED_SUDO_PASSWORD
    path = payload.get("path")
    b64 = payload.get("base64")
    password = payload.get("password") or CACHED_SUDO_PASSWORD
    if not path or not isinstance(b64, str):
        return {"id": id_, "type": "response",
                "error": "write_file_b64 requires a path and base64 string"}
    try:
        data = base64.b64decode(b64)
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": "base64 decode failed: %s" % err}
    try:
        if password:
            with tempfile.NamedTemporaryFile("wb", delete=False) as tf:
                tf.write(data)
                tf_path = tf.name
            try:
                proc = subprocess.run(
                    ["sudo", "-S", "-k", "cp", tf_path, path],
                    input=password + "\n",
                    capture_output=True,
                    text=True,
                    timeout=15,
                )
                if proc.returncode != 0:
                    err = proc.stderr.strip()
                    lower_err = err.lower()
                    if any(x in lower_err for x in ["incorrect password", "sorry, try again", "1 incorrect password attempt", "no password was provided"]):
                        return {"id": id_, "type": "response", "error": "Incorrect password. Please try again."}
                    return {"id": id_, "type": "response", "error": err or "Write failed"}
                CACHED_SUDO_PASSWORD = password
                return {"id": id_, "type": "response", "payload": {"success": True}}
            finally:
                if os.path.exists(tf_path):
                    os.unlink(tf_path)
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
        return {"id": id_, "type": "response", "payload": {"success": True}}
    except PermissionError:
        return {"id": id_, "type": "response", "error": "PERMISSION_DENIED"}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_exec_command(id_, payload):
    cmd = payload.get("command") or ""
    cwd = payload.get("cwd") or HOME
    try:
        p = subprocess.run(["/bin/bash", "-c", "cd %s && %s" % (_shq(cwd), cmd)],
                           capture_output=True, text=True, timeout=120)
        return {"id": id_, "type": "response", "payload": {
            "exitCode": p.returncode, "stdout": p.stdout or "", "stderr": p.stderr or ""}}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


# ── Interactive PTY sessions (embedded terminal) ───────────────────────────
def handle_pty_spawn(id_, payload):
    cols = max(10, int(payload.get("cols") or 80))
    rows = max(4, int(payload.get("rows") or 24))
    cwd = payload.get("cwd") or HOME
    if not os.path.isdir(cwd):
        cwd = HOME
    try:
        master, slave = pty.openpty()
        winsize = struct.pack("HHHH", rows, cols, 0, 0)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, winsize)
        fcntl.ioctl(master, termios.TIOCSWINSZ, winsize)

        pid = os.fork()
        if pid == 0:
            try:
                os.close(master)
                os.setsid()
                fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
                os.dup2(slave, 0)
                os.dup2(slave, 1)
                os.dup2(slave, 2)
                if slave > 2:
                    os.close(slave)
                os.chdir(cwd)
                env = dict(os.environ)
                env["TERM"] = "xterm-256color"
                env["COLORTERM"] = "truecolor"
                env["TERM_PROGRAM"] = "HyprCandy-Workspace"
                env["HYPRCANDY_WORKSPACE_TERM"] = "1"
                shell = os.environ.get("SHELL") or "/bin/bash"
                os.execve(shell, [shell], env)
            except Exception:
                os._exit(1)
        else:
            os.close(slave)
            os.set_blocking(master, False)
            session_id = secrets.token_hex(16)
            with _pty_lock:
                _pty_sessions[session_id] = {
                    "master": master,
                    "pid": pid,
                    "created": time.time(),
                }
            return {"id": id_, "type": "response", "payload": {"sessionId": session_id}}
    except Exception as err:
        return {"id": id_, "type": "response", "error": str(err)}


def handle_pty_write(id_, payload):
    session_id = payload.get("sessionId")
    data = payload.get("data") or ""
    with _pty_lock:
        sess = _pty_sessions.get(session_id)
    if not sess:
        return {"id": id_, "type": "response", "error": "PTY session not found"}
    try:
        raw = data.encode("utf-8") if isinstance(data, str) else bytes(data)
        os.write(sess["master"], raw)
        return {"id": id_, "type": "response", "payload": {"ok": True}}
    except Exception as err:
        return {"id": id_, "type": "response", "error": str(err)}


def handle_pty_resize(id_, payload):
    session_id = payload.get("sessionId")
    cols = max(10, int(payload.get("cols") or 80))
    rows = max(4, int(payload.get("rows") or 24))
    with _pty_lock:
        sess = _pty_sessions.get(session_id)
    if not sess:
        return {"id": id_, "type": "response", "error": "PTY session not found"}
    try:
        winsize = struct.pack("HHHH", rows, cols, 0, 0)
        fcntl.ioctl(sess["master"], termios.TIOCSWINSZ, winsize)
        try:
            os.kill(sess["pid"], signal.SIGWINCH)
        except ProcessLookupError:
            pass
        return {"id": id_, "type": "response", "payload": {"ok": True}}
    except Exception as err:
        return {"id": id_, "type": "response", "error": str(err)}


def handle_pty_kill(id_, payload):
    session_id = payload.get("sessionId")
    with _pty_lock:
        sess = _pty_sessions.pop(session_id, None)
    if sess:
        try:
            os.close(sess["master"])
        except Exception:
            pass
        try:
            os.kill(sess["pid"], signal.SIGTERM)
            time.sleep(0.05)
            os.kill(sess["pid"], signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            os.waitpid(sess["pid"], os.WNOHANG)
        except Exception:
            pass
    return {"id": id_, "type": "response", "payload": {"ok": True}}


def handle_fetch_url(id_, payload):
    url = str(payload.get("url") or "")
    if not re.match(r"^https?://", url, re.I):
        return {"id": id_, "type": "response",
                "error": "fetch_url requires an absolute http(s) URL"}
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "HyprCandyLauncher/1.0"})
        with urllib.request.urlopen(req, timeout=12) as resp:
            raw = resp.read()
        try:
            text = raw.decode("utf-8", "replace")
        except Exception:  # noqa: BLE001
            text = ""
        return {"id": id_, "type": "response",
                "payload": {"url": url, "text": text[:20000]}}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def handle_take_screenshot(id_, payload):
    shot_dir = os.path.join(HOME, "Pictures", "Screenshots")
    try:
        os.makedirs(shot_dir, exist_ok=True)
        ts = _dt.datetime.now().strftime("%Y%m%d_%H%M%S")
        filename = "screenshot_%s.png" % ts
        file_path = os.path.join(shot_dir, filename)
        args = ["grim"]
        region = payload.get("region")
        if isinstance(region, str) and region.strip():
            args += ["-g", region.strip()]
        args.append(file_path)
        p = subprocess.run(args, capture_output=True, text=True, timeout=15)
        if p.returncode == 0 and os.path.isfile(file_path):
            return {"id": id_, "type": "response", "payload": {"path": file_path, "filename": filename}}
        return {"id": id_, "type": "response",
                "error": (p.stderr or "").strip() or ("grim exited with code %d" % p.returncode)}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


# ── Clipboard (QtWebEngine blocks navigator.clipboard) ─────────────────────
def handle_copy_to_clipboard(id_, payload):
    text = payload.get("text")
    if not isinstance(text, str):
        return {"id": id_, "type": "response", "error": "copy_to_clipboard requires string text"}
    # Prefer wl-copy (Wayland), fall back to xclip/xsel for an X11 session.
    for cmd in (["wl-copy"], ["xclip", "-selection", "clipboard", "-in"],
                ["xsel", "--clipboard", "--input"]):
        try:
            p = subprocess.run(cmd, input=text.encode("utf-8"), timeout=5)
            if p.returncode == 0:
                return {"id": id_, "type": "response", "payload": {"ok": True}}
        except (FileNotFoundError, OSError):
            continue
        except Exception:  # noqa: BLE001
            continue
    return {"id": id_, "type": "response", "error": "no clipboard helper (wl-copy/xclip/xsel)"}


def handle_read_from_clipboard(id_, payload):
    for cmd in (["wl-paste", "--no-newline"], ["xclip", "-selection", "clipboard", "-out"],
                ["xsel", "--clipboard", "--output"]):
        try:
            p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5)
            if p.returncode == 0:
                text = p.stdout.decode("utf-8", errors="replace")
                return {"id": id_, "type": "response", "payload": {"text": text}}
        except (FileNotFoundError, OSError):
            continue
        except Exception:  # noqa: BLE001
            continue
    return {"id": id_, "type": "response", "error": "no clipboard helper (wl-paste/xclip/xsel)"}


# ── Filesystem change polling (external-edit auto-refresh) ─────────────────
def handle_stat_files(id_, payload):
    """Return {path: mtime_ms} for every requested path (0 when missing).

    One batched round-trip for the app's focus/interval poll: open editor
    paths plus the directories the explorer is showing, so the React side can
    diff mtimes against what it last loaded without a per-file request."""
    out = {}
    targets = set()
    for key in ("paths", "dirs"):
        val = payload.get(key)
        if isinstance(val, list):
            targets.update(str(x) for x in val if x)
    for path in targets:
        try:
            out[path] = int(os.stat(path).st_mtime * 1000)
        except OSError:
            out[path] = 0
    return {"id": id_, "type": "response", "payload": out}


# VCS / build dirs a recursive search should never descend into.
_SEARCH_SKIP = {".git", "node_modules", "__pycache__", ".venv", "venv",
                "target", "dist", "build", ".mypy_cache", ".cache"}


def handle_search_files(id_, payload):
    """Nautilus-style recursive name search under a root, ranked + bounded.

    Returns flat matches (dirs first, then shallowest, then name) so a deep
    file surfaces at the top even when its parent folders stay collapsed."""
    root = payload.get("root") or HOME
    query = str(payload.get("query") or "").strip().lower()
    limit = int(payload.get("limit") or 300)
    if not query:
        return {"id": id_, "type": "response", "payload": []}
    results = []
    scanned = 0
    # Bound the walk by wall-clock so a huge tree returns partial matches well
    # inside the client's request timeout instead of hanging the spinner.
    deadline = time.monotonic() + 6.0
    try:
        for dirpath, dirnames, filenames in os.walk(root):
            # Prune heavy/noise dirs only. Hidden dirs stay searchable because a
            # config tree keeps real files under dot-folders (e.g. .candyinstall).
            dirnames[:] = [d for d in dirnames if d not in _SEARCH_SKIP]
            for name in dirnames + filenames:
                scanned += 1
                if query not in name.lower():
                    continue
                full = os.path.join(dirpath, name)
                is_dir = os.path.isdir(full)
                try:
                    size = 0 if is_dir else os.path.getsize(full)
                except OSError:
                    size = 0
                results.append({
                    "name": name,
                    "path": full,
                    "isDir": bool(is_dir),
                    "size": int(size),
                    "relPath": os.path.relpath(full, root),
                    "depth": rel_depth(full, root),
                })
            if len(results) >= limit or scanned > 200000 or time.monotonic() > deadline:
                break
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}
    results.sort(key=lambda r: (not r["isDir"], r["depth"], r["name"].lower()))
    return {"id": id_, "type": "response", "payload": results[:limit]}


def rel_depth(path, root):
    return len(os.path.relpath(path, root).split("/"))


def handle_file_dialog(id_, payload):
    is_dir = bool(payload.get("directory"))
    save_mode = bool(payload.get("save"))
    curr = payload.get("currentFolder") or HOME
    suggested = payload.get("suggestedName")
    # Save As: zenity returns the chosen target without creating it (the app
    # writes the bytes). Pre-fill filename with dir+suggested and confirm any
    # overwrite. Open/directory mode keeps the trailing-slash browse hint.
    filename = os.path.join(curr, suggested) if (save_mode and suggested) else ("%s/" % curr)
    args = ["zenity", "--file-selection", "--filename=%s" % filename]
    if save_mode:
        args += ["--save", "--confirm-overwrite"]
        if payload.get("title"):
            args += ["--title=%s" % payload["title"]]
    elif is_dir:
        args.append("--directory")
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=120)
        picked = (p.stdout or "").strip() if p.returncode == 0 else None
        return {"id": id_, "type": "response", "payload": picked or None}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


# ── Durable store + live theme (Quickshell parity with the GJS launcher) ───
def handle_store_persist(id_, payload):
    """Atomically mirror the app's store blob to AGENT_STORE_PATH.

    The payload is written verbatim (it is already a JSON string from the
    app's persist path); temp+rename keeps a hard kill from truncating it."""
    try:
        raw = payload if isinstance(payload, str) else json.dumps(payload)
        os.makedirs(os.path.dirname(AGENT_STORE_PATH), exist_ok=True)
        tmp = AGENT_STORE_PATH + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(raw)
        os.replace(tmp, AGENT_STORE_PATH)
        return {"id": id_, "type": "response", "payload": {"ok": True}}
    except Exception as err:  # noqa: BLE001
        return {"id": id_, "type": "response", "error": str(err)}


def read_store_state():
    """Current durable blob parsed, or None (bootstrap omits it when absent)."""
    try:
        with open(AGENT_STORE_PATH, "r", encoding="utf-8") as f:
            return json.loads(f.read())
    except Exception:  # noqa: BLE001
        return None


def handle_theme(id_, _payload):
    """Re-read colors.css so QML can push a live theme_update after matugen.

    Returned as a ``theme_update`` DISPATCH (not a request/response) because
    the QML caller posts {action:'theme'} with no id and never registers a
    pending request — the shim dispatches whatever comes back straight into
    __hyprcandy_agent_dispatch, which only acts on the theme_update type."""
    return {"type": "theme_update", "payload": read_theme_map()}


# ── inotify-backed filesystem event feed (external-change detection) ──────
# The React app tells us exactly which directories it is showing (watch_paths);
# we run ONE non-recursive inotifywait over that bounded set and buffer touched
# paths. The app drains them (fs_drain) on a short tick, so updates are near-
# instant and independent of window focus — unlike mtime polling. Non-recursive
# keeps the watch count tiny (visible folders + open files' parents only), so a
# huge tree can never exhaust inotify limits.
FS_LOCK = threading.Lock()
FS_CHANGED = set()      # absolute paths touched since the last drain
FS_WATCH_DIRS = set()   # dirs the live inotifywait is monitoring
FS_PROC = None


def _fs_reader(proc):
    # Use explicit readline() (not `for line in stdout`) so each event is picked
    # up the instant it is written instead of waiting for Python's iterator to
    # fill its read-ahead buffer.
    try:
        stream = proc.stdout
        if stream is None:
            return
        readline = stream.readline
        while True:
            line = readline()
            if not line:
                break
            p = line.strip()
            if p:
                with FS_LOCK:
                    if len(FS_CHANGED) < 8000:
                        FS_CHANGED.add(p)
    except Exception:  # noqa: BLE001
        pass


def _fs_stop_watcher():
    global FS_PROC
    if FS_PROC:
        try:
            FS_PROC.kill()
            FS_PROC.wait(timeout=1)
        except Exception:  # noqa: BLE001
            pass
        FS_PROC = None


def _fs_restart_watcher(dirs):
    global FS_PROC, FS_WATCH_DIRS
    _fs_stop_watcher()
    FS_WATCH_DIRS = set(dirs)
    with FS_LOCK:
        FS_CHANGED.clear()
    if not dirs:
        return
    inotify_cmd = [
        "inotifywait", "-mq",
        "-e", "close_write", "-e", "create", "-e", "delete",
        "-e", "moved_to", "-e", "moved_from",
        "--format", "%w%f", *sorted(dirs),
    ]
    # inotifywait block-buffers stdout when piped; force line-buffering so a
    # single create/modify surfaces immediately rather than after a 4 KB flush.
    if shutil.which("stdbuf"):
        inotify_cmd = ["stdbuf", "-oL", *inotify_cmd]
    try:
        proc = subprocess.Popen(
            inotify_cmd,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
    except (FileNotFoundError, OSError):
        return  # inotifywait absent: the mtime-poll fallback still runs
    FS_PROC = proc
    threading.Thread(target=_fs_reader, args=(proc,), daemon=True).start()


def handle_watch_paths(id_, payload):
    dirs = [str(d) for d in (payload.get("dirs") or []) if d and os.path.isdir(d)]
    with FS_LOCK:
        same = set(dirs) == FS_WATCH_DIRS
    alive = FS_PROC is not None and FS_PROC.poll() is None
    if not (same and alive):
        _fs_restart_watcher(dirs)
    return {"id": id_, "type": "response", "payload": {"ok": True}}


def handle_fs_drain(id_, _payload):
    with FS_LOCK:
        paths = list(FS_CHANGED)
        FS_CHANGED.clear()
    return {"id": id_, "type": "response", "payload": {"paths": paths}}


ACTIONS = {
    "runtime_request": handle_runtime_request,
    "list_directory": handle_list_directory,
    "read_file": handle_read_file,
    "write_file": handle_write_file,
    "write_file_b64": handle_write_file_b64,
    "exec_command": handle_exec_command,
    "fetch_url": handle_fetch_url,
    "take_screenshot": handle_take_screenshot,
    "file_dialog": handle_file_dialog,
    "copy_to_clipboard": handle_copy_to_clipboard,
    "read_from_clipboard": handle_read_from_clipboard,
    "stat_files": handle_stat_files,
    "search_files": handle_search_files,
    "watch_paths": handle_watch_paths,
    "fs_drain": handle_fs_drain,
    "searxng_start": handle_searxng_start,
    "secret_store": handle_secret_store,
    "secret_lookup": handle_secret_lookup,
    "secret_clear": handle_secret_clear,
    "web_search": handle_web_search,
    "searxng_status": handle_searxng_status,
    "open_external_url": handle_open_external,
    "store_persist": handle_store_persist,
    "theme": handle_theme,
    "pty_spawn": handle_pty_spawn,
    "pty_write": handle_pty_write,
    "pty_resize": handle_pty_resize,
    "pty_kill": handle_pty_kill,
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):  # keep the launcher log quiet
        pass

    def _isolation_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")

    def _host_origin_ok(self):
        # Host must name this loopback server (a DNS-rebinding page sends its
        # own hostname and fails); Origin/Referer, when present, must be the
        # loopback origin. Shared by the /bridge gate and the raw-file media
        # route, both of which bind loopback and must reject cross-origin.
        host = (self.headers.get("Host") or "").split("/")[0].strip().lower()
        if host not in _ALLOWED_HOSTS:
            return False
        origin = (self.headers.get("Origin") or "").rstrip("/").lower()
        if origin and origin not in _ALLOWED_ORIGINS:
            return False
        referer = (self.headers.get("Referer") or "").lower()
        if not origin and referer and not any(
                referer.startswith(o) for o in _ALLOWED_ORIGINS):
            return False
        return True

    def _bridge_authorized(self):
        # Privileged /bridge dispatch additionally requires the per-session
        # token injected into the SPA; a foreign local process can forge
        # Host/Origin headers but cannot read that token, and a rebinding
        # page is already rejected by the Host check above.
        if not self._host_origin_ok():
            return False
        return self.headers.get("X-HC-Bridge") == BRIDGE_TOKEN


    def _respond(self, code, ctype, data, extra=None, head_only=False):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self._isolation_headers()
        if extra:
            for k, v in extra.items():
                self.send_header(k, v)
        self.end_headers()
        if not head_only:
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def _serve_index(self, fp, head_only):
        # Read the SPA shell and splice the bridge shim in before the first
        # <script> so it is installed at document-start, ahead of the bundle.
        # The per-session token global is emitted immediately BEFORE the shim
        # so the shim's own fetches (and the bootstrap pull) can present it.
        # Store state and theme vars are pre-injected synchronously so React
        # mounts with the exact durable state on frame 0, preventing any FOUC.
        try:
            with open(fp, "rb") as f:
                html = f.read().decode("utf-8", "replace")
            store_state = read_store_state()
            store_json = json.dumps(store_state) if store_state else "null"
            store_json = store_json.replace("</script>", "<\\/script>").replace("<!--", "<\\!--")
            theme_map = read_theme_map()
            theme_json = json.dumps(theme_map) if theme_map else "null"
            theme_json = theme_json.replace("</script>", "<\\/script>").replace("<!--", "<\\!--")
            inject = ("<script>window.__HC_BRIDGE_TOKEN='%s';window.__hyprcandyPendingStoreState=%s;window.__hyprcandyThemeVars=%s;</script>"
                      % (BRIDGE_TOKEN, store_json, theme_json)) + BRIDGE_SHIM
            if "<head" in html:
                idx = html.lower().index("<head")
                close = html.find(">", idx)
                html = html[:close + 1] + inject + html[close + 1:]
            else:
                html = inject + html
            data = html.encode("utf-8")
            self._respond(200, "text/html; charset=utf-8", data,
                          extra={"Cache-Control": "no-cache"}, head_only=head_only)
        except Exception as err:  # noqa: BLE001
            sys.stderr.write("hc-agent index inject error: %s\n" % err)
            self._send_file(fp, head_only, "no-cache")

    def _send_file(self, fp, head_only, cache):
        try:
            size = os.path.getsize(fp)
            rng = self.headers.get("Range")
            if rng and rng.startswith("bytes=") and size > 0:
                spec = rng[6:].strip().split("-")
                start = int(spec[0]) if spec[0] else 0
                end = int(spec[1]) if len(spec) > 1 and spec[1] else size - 1
                if end >= size:
                    end = size - 1
                if start > end:
                    self._respond(416, "text/plain", b"", head_only=head_only)
                    return
                length = end - start + 1
                with open(fp, "rb") as f:
                    f.seek(start)
                    data = f.read(length)
                self._respond(206, guess(fp), data, extra={
                    "Accept-Ranges": "bytes",
                    "Content-Range": "bytes %d-%d/%d" % (start, end, size),
                    "Cache-Control": cache,
                }, head_only=head_only)
            else:
                with open(fp, "rb") as f:
                    data = f.read()
                self._respond(200, guess(fp), data, extra={
                    "Accept-Ranges": "bytes",
                    "Cache-Control": cache,
                }, head_only=head_only)
        except Exception as err:  # noqa: BLE001
            sys.stderr.write("hc-agent serve error %s: %s\n" % (fp, err))
            self._respond(500, "text/plain", b"server error", head_only=head_only)

    def _media(self, path, head_only):
        # This route streams an arbitrary absolute path (local media
        # previews). Reject any request that is not clearly aimed at this
        # loopback origin so a rebinding page can't exfiltrate files; a
        # same-user local process could read the disk directly anyway.
        if not self._host_origin_ok():
            self.close_connection = True
            self._respond(403, "text/plain", b"forbidden", head_only=head_only)
            return
        target = unquote(path[len("/_media_file/"):])
        if not target.startswith("/"):
            target = "/" + target
        if not os.path.isfile(target):
            self._respond(404, "text/plain", b"not found", head_only=head_only)
            return
        self._send_file(target, head_only, "public, max-age=3600")

    def _is_index(self, fp):
        return os.path.basename(fp) == "index.html"

    def _static(self, path, head_only):
        rel = unquote(path.split("?", 1)[0]).lstrip("/")
        if rel == "" or rel.endswith("/"):
            rel += "index.html"
        if ".." in rel.split("/"):
            self._respond(404, "text/plain", b"not found", head_only=head_only)
            return
        fp = os.path.normpath(os.path.join(DIST, *rel.split("/")))
        # Boundary-safe containment: a sibling dir that merely shares the
        # DIST name prefix (e.g. "dist-evil") must NOT pass the check.
        if not (fp == DIST or fp.startswith(DIST + os.sep)) or not os.path.isfile(fp):
            idx = os.path.join(DIST, "index.html")
            base = os.path.basename(rel)
            if "." not in base and os.path.isfile(idx):
                fp = idx  # SPA fallback for client-side routes
            else:
                self._respond(404, "text/plain", b"not found", head_only=head_only)
                return
        if self._is_index(fp):
            self._serve_index(fp, head_only)
        else:
            self._send_file(fp, head_only, "no-cache")

    def _pty_stream(self):
        """SSE endpoint: GET /pty/stream?id=<sessionId>&token=<BRIDGE_TOKEN>
        Streams PTY stdout as base64-encoded SSE data events until the session
        exits or the client disconnects."""
        if not self._host_origin_ok():
            self.close_connection = True
            self._respond(403, "text/plain", b"forbidden")
            return
        qs = parse_qs(self.path.split("?", 1)[1] if "?" in self.path else "")
        token = (qs.get("token") or [""])[0]
        if token != BRIDGE_TOKEN:
            self.close_connection = True
            self._respond(403, "text/plain", b"forbidden")
            return
        session_id = (qs.get("id") or [""])[0]
        with _pty_lock:
            sess = _pty_sessions.get(session_id)
        if not sess:
            self._respond(404, "text/plain", b"session not found")
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "keep-alive")
        self.send_header("X-Accel-Buffering", "no")
        self._isolation_headers()
        self.end_headers()
        try:
            self.wfile.flush()
        except Exception:
            pass

        master = sess["master"]
        last_ping = time.time()
        try:
            while True:
                with _pty_lock:
                    alive = session_id in _pty_sessions
                if not alive:
                    break
                try:
                    r, _, _ = select.select([master], [], [], 0.1)
                except (ValueError, OSError):
                    break
                if r:
                    try:
                        chunk = os.read(master, 4096)
                    except (BlockingIOError, InterruptedError):
                        continue
                    except OSError:
                        break
                    if not chunk:
                        break
                    b64 = base64.b64encode(chunk).decode("ascii")
                    msg = ("data: %s\n\n" % b64).encode("utf-8")
                    try:
                        self.wfile.write(msg)
                        self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError, OSError):
                        break

                now = time.time()
                if now - last_ping > 15:
                    last_ping = now
                    try:
                        self.wfile.write(b": ping\n\n")
                        self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError, OSError):
                        break

                # Check if child exited
                try:
                    r2 = os.waitpid(sess["pid"], os.WNOHANG)
                    if r2[0] != 0:
                        # Child done; drain remaining output then stop
                        try:
                            remaining = os.read(master, 65536)
                            if remaining:
                                b64 = base64.b64encode(remaining).decode("ascii")
                                self.wfile.write(("data: %s\n\n" % b64).encode("utf-8"))
                                self.wfile.flush()
                        except OSError:
                            pass
                        break
                except (ChildProcessError, OSError):
                    break
        except Exception:  # noqa: BLE001
            pass
        # Send a close event
        try:
            self.wfile.write(b"event: close\ndata: {}\n\n")
            self.wfile.flush()
        except Exception:  # noqa: BLE001
            pass
        # Reap session
        with _pty_lock:
            _pty_sessions.pop(session_id, None)

    def _dispatch(self, head_only):
        if self.path.startswith("/_media_file/"):
            self._media(self.path, head_only)
        elif self.path.startswith("/pty/stream"):
            self._pty_stream()
        else:
            self._static(self.path, head_only)

    def do_GET(self):
        self._dispatch(False)

    def do_HEAD(self):
        self._dispatch(True)

    def do_POST(self):
        if self.path.split("?", 1)[0] != "/bridge":
            self._respond(404, "text/plain", b"not found")
            return
        if not self._bridge_authorized():
            # Do not read/dispatch the body. Close the keep-alive connection
            # so the unread request payload can't desync the next request.
            self.close_connection = True
            self._respond(403, "application/json", json.dumps(
                {"type": "response", "error": "bridge access denied"}).encode())
            return
        try:
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length).decode("utf-8", "replace") if length else "{}"
            msg = json.loads(raw)
        except Exception as err:  # noqa: BLE001
            self._respond(400, "application/json",
                          json.dumps({"type": "response",
                                      "error": "bad json: %s" % err}).encode())
            return
        action = msg.get("action")
        id_ = msg.get("id")
        payload = msg.get("payload") or {}
        if action == "bootstrap":
            body = json.dumps({
                "theme": read_theme_map(),
                "store_state": read_store_state(),
                "runtime_config": {
                    "homeDir": HOME,
                    "defaultProjectRoot": DEFAULT_PROJECT_ROOT,
                    "runtimeUrl": RUNTIME_URL,
                    "bridge": "quickshell-loopback",
                },
            }).encode("utf-8")
            self._respond(200, "application/json", body)
            return
        if action in ("console_log", "client_error", "model_status_update",
                      "workspace_startup_state"):
            # Non-privileged / bookkeeping — acknowledge without work.
            extra = {"enabled": True} if action == "workspace_startup_state" else None
            resp = {"id": id_, "type": "response", "payload": extra or {"ok": True}}
            self._respond(200, "application/json", json.dumps(resp).encode())
            return
        handler = ACTIONS.get(action)
        if handler is None:
            self._respond(200, "application/json", json.dumps(
                {"id": id_, "type": "response", "payload": {"ok": True}}).encode())
            return
        try:
            result = handler(id_, payload)
        except Exception as err:  # noqa: BLE001
            result = {"id": id_, "type": "response", "error": str(err)}
        self._respond(200, "application/json", json.dumps(result).encode())


def main():
    import atexit
    import signal

    atexit.register(_fs_stop_watcher)

    def _on_term(_signum, _frame):
        _fs_stop_watcher()
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, _on_term)
    signal.signal(signal.SIGINT, _on_term)

    if not os.path.isfile(os.path.join(DIST, "index.html")):
        sys.stderr.write("hc-agent: dist index.html not found at %s\n" % DIST)
        return 0  # nothing to serve; exit quietly
    try:
        srv = ThreadingHTTPServer((HOST, PORT), Handler)
    except OSError as err:
        # Port already bound by a warm instance / the GJS launcher: fine.
        sys.stderr.write("hc-agent: %s:%d unavailable (%s); assuming warm instance\n"
                         % (HOST, PORT, err))
        return 0
    sys.stderr.write("hc-agent: serving %s on http://%s:%d/ (runtime %s)\n"
                     % (DIST, HOST, PORT, RUNTIME_URL))
    sys.stderr.flush()
    try:
        srv.serve_forever()
    except (KeyboardInterrupt, SystemExit):
        pass
    finally:
        _fs_stop_watcher()
    return 0


if __name__ == "__main__":
    sys.exit(main())
