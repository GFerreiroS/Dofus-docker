#!/usr/bin/env python3
"""Static file server + quality-control API for the WebRTC web client.

Usage: webserver.py <port> <root> <user> <password>

Serves the browser client (HTTP Basic Auth) and a small control API:
  GET  /api/quality -> current {resolution, fps, bitrate} (kbps)
  POST /api/quality {resolution?, fps?, bitrate?} -> persists overrides under
       ~/.webrtc/ and restarts the `streamer` program so the pipeline re-negotiates
       at the new settings (the WebRTC analogue of the VNC resolution picker).
"""
import base64
import json
import os
import re
import subprocess
import sys
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
ROOT = sys.argv[2]
USER = sys.argv[3]
PASSWORD = sys.argv[4]
_EXPECTED = "Basic " + base64.b64encode(f"{USER}:{PASSWORD}".encode()).decode()

QDIR = os.path.expanduser("~/.webrtc")
# X display of the rootful-Xwayland session (session.sh uses :71 by default).
PASTE_DISPLAY = ":" + os.environ.get("XWAYLAND_DISPLAY_NUM", "71")
DEFAULTS = {
    "resolution": os.environ.get("RESOLUTION", "1920x1080"),
    "fps": os.environ.get("FRAMERATE", "60"),
    "bitrate": os.environ.get("WEBRTC_BITRATE", "20000"),  # kbps
}
# Accept only sane values (defends the shell that reads these files).
VALIDATORS = {
    "resolution": lambda v: bool(re.fullmatch(r"\d{3,5}x\d{3,5}", v)),
    "fps": lambda v: v.isdigit() and 5 <= int(v) <= 240,
    "bitrate": lambda v: v.isdigit() and 500 <= int(v) <= 100000,
}


def read_current():
    out = dict(DEFAULTS)
    for k in out:
        p = os.path.join(QDIR, k)
        try:
            with open(p) as f:
                val = f.read().strip()
            if val:
                out[k] = val
        except OSError:
            pass
    return out


class Handler(SimpleHTTPRequestHandler):
    def end_headers(self):
        # Never cache the client — otherwise a browser keeps an old index.html and
        # client updates never take effect even on hard refresh.
        self.send_header("Cache-Control", "no-store, must-revalidate")
        super().end_headers()

    def do_AUTHHEAD(self):
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="Dofus"')
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _authed(self):
        return self.headers.get("Authorization", "") == _EXPECTED

    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self._authed():
            return self.do_AUTHHEAD()
        if self.path.rstrip("/") == "/api/quality":
            return self._json(200, read_current())
        return super().do_GET()

    def do_HEAD(self):
        if not self._authed():
            return self.do_AUTHHEAD()
        return super().do_HEAD()

    def _do_paste(self):
        # Type the host clipboard text into the focused X window (webrtcsink has no
        # clipboard sync). xdotool reads the text from stdin so any characters are
        # safe; --clearmodifiers avoids a held Ctrl/Shift mangling it.
        try:
            n = int(self.headers.get("Content-Length", 0))
            data = json.loads(self.rfile.read(n) or b"{}")
        except (ValueError, json.JSONDecodeError):
            return self._json(400, {"error": "bad json"})
        text = str(data.get("text", ""))
        if not text:
            return self._json(400, {"error": "no text"})
        if len(text) > 10000:
            return self._json(400, {"error": "too long"})
        env = dict(os.environ, DISPLAY=PASTE_DISPLAY, HOME=os.path.expanduser("~"))
        r = subprocess.run(
            ["xdotool", "type", "--clearmodifiers", "--file", "-"],
            input=text.encode(), env=env, capture_output=True,
        )
        if r.returncode != 0:
            return self._json(500, {"error": "xdotool failed", "detail": r.stderr.decode()[:200]})
        return self._json(200, {"typed": len(text)})

    def do_POST(self):
        if not self._authed():
            return self.do_AUTHHEAD()
        if self.path.rstrip("/") == "/api/paste":
            return self._do_paste()
        if self.path.rstrip("/") != "/api/quality":
            return self._json(404, {"error": "not found"})
        try:
            n = int(self.headers.get("Content-Length", 0))
            data = json.loads(self.rfile.read(n) or b"{}")
        except (ValueError, json.JSONDecodeError):
            return self._json(400, {"error": "bad json"})

        os.makedirs(QDIR, exist_ok=True)
        applied = {}
        for key, validate in VALIDATORS.items():
            if key in data:
                val = str(data[key]).strip()
                if not validate(val):
                    return self._json(400, {"error": f"invalid {key}: {val}"})
                with open(os.path.join(QDIR, key), "w") as f:
                    f.write(val)
                applied[key] = val
        # Restart the pipeline so it re-reads the overrides; the browser client
        # auto-reconnects when the producer reappears.
        subprocess.run(
            ["supervisorctl", "-c", "/etc/supervisor/supervisord.conf", "restart", "streamer"],
            capture_output=True,
        )
        return self._json(200, {"applied": applied, "current": read_current()})

    def log_message(self, *args):
        pass  # quiet


if __name__ == "__main__":
    handler = partial(Handler, directory=ROOT)
    ThreadingHTTPServer(("0.0.0.0", PORT), handler).serve_forever()
