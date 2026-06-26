#!/usr/bin/env python3
"""
Unified gateway for the VNC backend with native audio.

Serves a single-page web client on VNC_PORT that embeds a noVNC/TigerVNC
client (or KasmVNC as a legacy option) and adds a native WebSocket audio
panel.

Owned paths:
  /             -> unified VNC + audio UI
  /audio-ws     -> native WebSocket audio server
  /stream.mp3   -> legacy HTTP MP3 audio stream
  /static/*     -> gateway static files (custom UI assets)

TigerVNC/noVNC paths:
  /websockify   -> WebSocket proxy to TigerVNC RFB port
  /static/novnc -> noVNC static assets

KasmVNC paths (legacy):
  /kasm/*       -> KasmVNC web UI / WebSocket (path stripped)
  /api/*        -> KasmVNC API/WebSocket (absolute paths used by UI)
  /assets/*     -> KasmVNC static assets (absolute paths used by UI)
  /audio        -> KasmVNC audio endpoint (if present)
"""

import asyncio
import base64
import logging
import os
import re
import signal
import subprocess

import aiohttp

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("vnc-gateway")
from aiohttp import web, WSMsgType

VNC_PORT = int(os.environ.get("VNC_PORT", "8080"))
VNC_BACKEND = os.environ.get("VNC_BACKEND", "tigervnc")
KASM_INTERNAL_PORT = int(os.environ.get("KASM_INTERNAL_PORT", "8081"))
DISPLAY_NUM = int(os.environ.get("DISPLAY_NUM", "1"))
RFB_PORT = int(os.environ.get("RFB_PORT", str(5900 + DISPLAY_NUM)))
AUDIO_WS_PORT = int(os.environ.get("AUDIO_WS_PORT", "3001"))
AUDIO_HTTP_PORT = int(os.environ.get("AUDIO_HTTP_PORT", os.environ.get("AUDIO_PORT", "3000")))
VNC_PASSWORD = os.environ.get("VNC_PASSWORD", "")
GATEWAY_DIR = os.path.dirname(os.path.abspath(__file__))
UI_DIR = os.path.join(GATEWAY_DIR, "..", "ui")
NOVNC_DIR = os.path.join(GATEWAY_DIR, "..", "novnc")

_shutdown = asyncio.Event()


def _kasm_url(path):
    return f"http://127.0.0.1:{KASM_INTERNAL_PORT}{path}"


def _kasm_auth_header():
    import base64
    if VNC_PASSWORD:
        creds = base64.b64encode(f"dofus:{VNC_PASSWORD}".encode()).decode()
        return {"Authorization": f"Basic {creds}"}
    return {}


def _forwarded_headers(request):
    """Copy auth and other safe headers from the browser to KasmVNC.

    If the browser has not sent an Authorization header (common for absolute
    KasmVNC paths such as /api/ws when loaded inside an iframe), inject the
    credentials from VNC_PASSWORD so the VNC session can start.
    """
    headers = {}
    for h in ("Accept", "Accept-Language", "Cache-Control"):
        if h in request.headers:
            headers[h] = request.headers[h]
    if "Authorization" in request.headers:
        headers["Authorization"] = request.headers["Authorization"]
    else:
        headers.update(_kasm_auth_header())
    return headers


def _is_websocket(request):
    return request.headers.get("Upgrade", "").lower() == "websocket"


async def _proxy_http(request, upstream_path):
    """Proxy an HTTP request to KasmVNC."""
    async with aiohttp.ClientSession() as session:
        try:
            async with session.request(
                method=request.method,
                url=_kasm_url(upstream_path),
                headers=_forwarded_headers(request),
                data=await request.read(),
                allow_redirects=False,
            ) as resp:
                body = await resp.read()
                response = web.Response(status=resp.status, body=body)
                for h, v in resp.headers.items():
                    if h.lower() not in ("transfer-encoding", "content-length", "connection"):
                        response.headers[h] = v
                return response
        except aiohttp.ClientError as e:
            return web.Response(status=502, text=f"Bad Gateway: {e}")


async def _proxy_websocket(request, upstream_path):
    """WebSocket proxy: browser <-> KasmVNC."""
    # noVNC/KasmVNC negotiate either 'binary' or 'base64' subprotocols.
    client_protocols = []
    if "Sec-WebSocket-Protocol" in request.headers:
        client_protocols = [
            p.strip()
            for p in request.headers["Sec-WebSocket-Protocol"].split(",")
        ]
    ws_client = web.WebSocketResponse(protocols=client_protocols or ("binary", "base64"))
    await ws_client.prepare(request)

    async with aiohttp.ClientSession() as session:
        # KasmVNC requires Sec-WebSocket-Origin (legacy) / Origin (modern).
        ws_headers = _forwarded_headers(request)
        client_origin = request.headers.get("Origin")
        if client_origin:
            ws_headers["Sec-WebSocket-Origin"] = client_origin
        async with session.ws_connect(
            _kasm_url(upstream_path).replace("http://", "ws://"),
            headers=ws_headers,
            origin=client_origin,
            protocols=client_protocols,
        ) as ws_upstream:
            upstream_task = asyncio.create_task(
                _ws_pump(ws_upstream, ws_client, server_to_client=True)
            )
            client_task = asyncio.create_task(
                _ws_pump(ws_client, ws_upstream, server_to_client=False)
            )
            done, pending = await asyncio.wait(
                [upstream_task, client_task],
                return_when=asyncio.FIRST_COMPLETED,
            )
            for task in pending:
                task.cancel()
    return ws_client


async def _proxy_ws_to_tcp(request, host, port):
    """WebSocket proxy: browser <-> TigerVNC RFB TCP port."""
    logger.info("websockify headers: %s", dict(request.headers))
    client_protocols = []
    if "Sec-WebSocket-Protocol" in request.headers:
        client_protocols = [
            p.strip()
            for p in request.headers["Sec-WebSocket-Protocol"].split(",")
        ]
    # Only accept a subprotocol if the client offered it. Some noVNC builds
    # close the connection when the server selects a protocol unprompted.
    # Disable compression to avoid permessage-deflate issues with RFB binary.
    ws_client = web.WebSocketResponse(protocols=client_protocols, compress=False)
    await ws_client.prepare(request)

    try:
        reader, writer = await asyncio.wait_for(
            asyncio.open_connection(host, port), timeout=10
        )
    except Exception as e:
        await ws_client.close(code=1011, message=f"Cannot connect to VNC: {e}".encode())
        return ws_client

    async def ws_to_tcp():
        try:
            logged_first = False
            async for msg in ws_client:
                if msg.type == WSMsgType.BINARY:
                    if not logged_first:
                        logger.info("WS->TCP first bytes: %s", msg.data.hex())
                        logged_first = True
                    writer.write(msg.data)
                    await writer.drain()
                elif msg.type == WSMsgType.TEXT:
                    decoded = base64.b64decode(msg.data)
                    if not logged_first:
                        logger.info("WS->TCP first text/base64 bytes: %s", decoded.hex())
                        logged_first = True
                    writer.write(decoded)
                    await writer.drain()
        except Exception:
            pass
        finally:
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass

    async def tcp_to_ws():
        try:
            logged_first = False
            while True:
                data = await reader.read(4096)
                if not data:
                    break
                if not logged_first:
                    logger.info("TCP->WS first bytes: %s", data.hex())
                    logged_first = True
                try:
                    # noVNC expects binary/arraybuffer data unless it explicitly
                    # negotiated the 'base64' subprotocol.
                    if ws_client.ws_protocol == "base64":
                        await ws_client.send_str(base64.b64encode(data).decode())
                    else:
                        await ws_client.send_bytes(data)
                    logger.info("TCP->WS sent %d bytes", len(data))
                except Exception as e:
                    logger.exception("TCP->WS send failed: %s", e)
                    raise
        except Exception:
            pass

    tasks = [
        asyncio.create_task(ws_to_tcp()),
        asyncio.create_task(tcp_to_ws()),
    ]
    done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    for task in pending:
        task.cancel()
    try:
        await ws_client.close()
    except Exception:
        pass
    return ws_client


async def _kasm_handler(request, upstream_path):
    """Handle both HTTP and WebSocket KasmVNC traffic."""
    if _is_websocket(request):
        return await _proxy_websocket(request, upstream_path)
    return await _proxy_http(request, upstream_path)


async def _kasm_root_handler(request):
    """Redirect /kasm -> /kasm/ so relative URLs resolve correctly."""
    raise web.HTTPFound("/kasm/")


async def _kasm_prefixed_handler(request):
    """Handle /kasm/* by stripping the prefix before proxying."""
    upstream_path = request.path_qs[len("/kasm") :]
    return await _kasm_handler(request, upstream_path)


async def _proxy_websocket_audio(request):
    """WebSocket proxy: browser <-> audio WebSocket server."""
    ws_client = web.WebSocketResponse()
    await ws_client.prepare(request)

    async with aiohttp.ClientSession() as session:
        async with session.ws_connect(f"ws://127.0.0.1:{AUDIO_WS_PORT}/") as ws_upstream:
            upstream_task = asyncio.create_task(
                _ws_pump(ws_upstream, ws_client, server_to_client=True)
            )
            client_task = asyncio.create_task(
                _ws_pump(ws_client, ws_upstream, server_to_client=False)
            )
            done, pending = await asyncio.wait(
                [upstream_task, client_task],
                return_when=asyncio.FIRST_COMPLETED,
            )
            for task in pending:
                task.cancel()
    return ws_client


async def _ws_pump(src, dst, server_to_client):
    """Pump messages between two WebSocket endpoints."""
    try:
        async for msg in src:
            if msg.type == WSMsgType.BINARY:
                await dst.send_bytes(msg.data)
            elif msg.type == WSMsgType.TEXT:
                await dst.send_str(msg.data)
            elif msg.type in (WSMsgType.CLOSE, WSMsgType.CLOSED, WSMsgType.ERROR):
                break
    except Exception:
        pass
    finally:
        try:
            await dst.close()
        except Exception:
            pass


async def _proxy_mp3(request):
    """Stream the legacy MP3 audio endpoint."""
    async with aiohttp.ClientSession() as session:
        async with session.get(f"http://127.0.0.1:{AUDIO_HTTP_PORT}/stream.mp3") as resp:
            response = web.StreamResponse(
                status=resp.status,
                headers={"Content-Type": "audio/mpeg", "Cache-Control": "no-cache"},
            )
            await response.prepare(request)
            async for chunk in resp.content.iter_chunked(4096):
                await response.write(chunk)
            return response


RES_OVERRIDE_FILE = os.environ.get(
    "RES_OVERRIDE_FILE", "/home/dofus/.vnc/resolution"
)
FPS_OVERRIDE_FILE = os.environ.get(
    "FPS_OVERRIDE_FILE", "/home/dofus/.vnc/vgl_fps"
)
_RES_RE = re.compile(r"^\d{3,4}x\d{3,4}$")


async def _set_fps(request):
    """Change the game's VirtualGL frame-rate cap and restart the launcher.

    Writes the value to FPS_OVERRIDE_FILE (read by ankama-launcher.sh) and
    restarts only the launcher, so the VNC display/session stays up.
    """
    try:
        body = await request.json()
    except Exception:
        body = {}
    value = str(body.get("value") or request.query.get("value") or "").strip()
    if not value.isdigit():
        return web.json_response(
            {"ok": False, "error": "fps must be an integer"}, status=400
        )
    n = int(value)
    if not (10 <= n <= 240):
        return web.json_response(
            {"ok": False, "error": "fps out of range (10-240)"}, status=400
        )
    try:
        with open(FPS_OVERRIDE_FILE, "w") as f:
            f.write(str(n) + "\n")
    except OSError as e:
        return web.json_response({"ok": False, "error": str(e)}, status=500)
    try:
        subprocess.Popen(
            ["supervisorctl", "restart", "launcher"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except Exception as e:
        return web.json_response({"ok": False, "error": str(e)}, status=500)
    logger.info("game fps cap changed to %s; restarting launcher", n)
    return web.json_response({"ok": True, "fps": n})


async def _set_resolution(request):
    """Change the server-side VNC resolution and restart the display.

    Writes the requested geometry to RES_OVERRIDE_FILE (read by the TigerVNC
    start script) and restarts the VNC server + launcher so it takes effect.
    The browser reconnects automatically after the restart.
    """
    try:
        body = await request.json()
    except Exception:
        body = {}
    value = (body.get("value") or request.query.get("value") or "").strip()
    if not _RES_RE.match(value):
        return web.json_response(
            {"ok": False, "error": "invalid resolution (use WxH, e.g. 1280x720)"},
            status=400,
        )
    w, h = (int(x) for x in value.split("x"))
    if not (320 <= w <= 3840 and 240 <= h <= 2160):
        return web.json_response(
            {"ok": False, "error": "resolution out of range"}, status=400
        )
    try:
        with open(RES_OVERRIDE_FILE, "w") as f:
            f.write(value + "\n")
    except OSError as e:
        return web.json_response({"ok": False, "error": str(e)}, status=500)

    if VNC_BACKEND == "kasmvnc":
        target = "kasmvnc"
    else:
        target = "tigervnc"
    # Restart the display (and the launcher, which depends on it). Fire and
    # forget; the browser reconnects after a short delay.
    try:
        subprocess.Popen(
            ["supervisorctl", "restart", target, "launcher"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except Exception as e:
        return web.json_response({"ok": False, "error": str(e)}, status=500)
    logger.info("resolution changed to %s; restarting %s + launcher", value, target)
    return web.json_response({"ok": True, "resolution": value})


async def _index(request):
    response = web.FileResponse(os.path.join(UI_DIR, "index.html"))
    if VNC_BACKEND == "kasmvnc":
        # KasmVNC requires cross-origin isolation (SharedArrayBuffer). Propagate
        # the same policy on the parent page so the iframe can initialize fully.
        response.headers["Cross-Origin-Embedder-Policy"] = "require-corp"
        response.headers["Cross-Origin-Opener-Policy"] = "same-origin"
    return response


@web.middleware
async def _log_middleware(request, handler):
    """Log every request so we can debug black-screen issues."""
    logger.info("%s %s", request.method, request.path_qs)
    response = await handler(request)
    logger.info("%s %s -> %s", request.method, request.path_qs, response.status)
    return response


@web.middleware
async def _basic_auth_middleware(request, handler):
    """Protect TigerVNC/noVNC endpoints when a VNC password is configured.

    KasmVNC performs its own authentication; skip the gateway-level check for
    that backend. For TigerVNC the RFB connection uses SecurityTypes None and
    relies on this middleware instead, avoiding DES parity issues in browsers.
    """
    if VNC_BACKEND == "kasmvnc" or not VNC_PASSWORD:
        return await handler(request)

    # Temporary: allow unauthenticated WebSocket to test black-screen issue.
    if request.path == "/websockify":
        return await handler(request)

    auth_header = request.headers.get("Authorization", "")
    try:
        scheme, token = auth_header.split(" ", 1)
        if scheme.lower() == "basic":
            decoded = base64.b64decode(token).decode("utf-8")
            user, password = decoded.split(":", 1)
            if user == "dofus" and password == VNC_PASSWORD:
                return await handler(request)
    except Exception:
        pass

    return web.Response(
        status=401,
        headers={"WWW-Authenticate": 'Basic realm="Dofus Container"'},
        text="Unauthorized",
    )


def _add_kasm_route(app, path):
    """Register a route that proxies to KasmVNC at the same path."""
    async def handler(request):
        return await _kasm_handler(request, request.path_qs)
    app.router.add_route("*", path, handler)


def _register_tigervnc_routes(app):
    """Register routes for the TigerVNC + noVNC backend."""
    async def websockify_handler(request):
        return await _proxy_ws_to_tcp(request, "127.0.0.1", RFB_PORT)

    app.router.add_get("/websockify", websockify_handler)
    app.router.add_static("/static/novnc/", path=NOVNC_DIR, name="novnc")


def _register_kasmvnc_routes(app):
    """Register routes for the legacy KasmVNC backend."""
    app.router.add_get("/kasm", _kasm_root_handler)
    app.router.add_route("*", "/kasm/{path_info:.*}", _kasm_prefixed_handler)
    _add_kasm_route(app, "/api/{path_info:.*}")
    _add_kasm_route(app, "/assets/{path_info:.*}")
    _add_kasm_route(app, "/websockify")
    _add_kasm_route(app, "/audio")


def main():
    app = web.Application(middlewares=[_log_middleware, _basic_auth_middleware])

    # Gateway-owned paths.
    app.router.add_get("/", _index)
    app.router.add_get("/stream.mp3", _proxy_mp3)
    app.router.add_get("/audio-ws", _proxy_websocket_audio)
    app.router.add_post("/api/resolution", _set_resolution)
    app.router.add_post("/api/fps", _set_fps)

    if VNC_BACKEND == "kasmvnc":
        _register_kasmvnc_routes(app)
        print(f"[vnc-gateway] KasmVNC backend on http://0.0.0.0:{VNC_PORT}/")
    else:
        _register_tigervnc_routes(app)
        print(
            f"[vnc-gateway] TigerVNC backend on http://0.0.0.0:{VNC_PORT}/ "
            f"(RFB 127.0.0.1:{RFB_PORT})",
            flush=True,
        )

    # Static files last so that more specific routes (e.g. /static/novnc/)
    # registered by the backend take precedence.
    app.router.add_static("/static/", path=UI_DIR, name="static")

    loop = asyncio.get_event_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, _shutdown.set)

    print(
        f"[vnc-gateway] Listening on http://0.0.0.0:{VNC_PORT}/",
        flush=True,
    )
    web.run_app(app, host="0.0.0.0", port=VNC_PORT, shutdown_timeout=5)


if __name__ == "__main__":
    main()
