# WebRTC backend (GPU-native: gst-wayland-display + webrtcsink)

GPU-encoded, low-latency streaming of Dofus to a **plain browser** — the "smooth
*and* in-browser" backend. A from-scratch GPU-native pipeline
([games-on-whales/gst-wayland-display](https://github.com/games-on-whales/gst-wayland-display)
+ [gst-plugins-rs `webrtcsink`](https://gitlab.freedesktop.org/gstreamer/gst-plugins-rs))
that targets **smooth 1080p60**. It replaces the earlier Selkies-GStreamer
attempt, which was CPU-bound (`ximagesrc`/VirtualGL capture) and capped ~20 fps.

```
VNC_BACKEND=webrtc      # alias: selkies (back-compat)
```

> **Use Chrome, not Firefox** — Firefox's H.264 WebRTC decode stutters.

## Separate image (important)

Unlike every other backend, WebRTC runs from its **own image**
(`backends/webrtc/Dockerfile`, `ubuntu:24.04`) with its own entrypoint + supervisor.
The other backends (tigervnc/kasmvnc/x11vnc/sunshine) share the `debian:12` image
and are **completely untouched** by this backend. `setup.sh` points compose at the
webrtc Dockerfile (and a distinct image tag) when you pick `webrtc`.

Why ubuntu:24.04: `gst-wayland-display` needs GStreamer 1.24 + a modern Rust
(edition 2024), neither of which bookworm has.

## How it compares

|                        | TigerVNC (default) | Sunshine        | **WebRTC (this)** |
|------------------------|--------------------|-----------------|-------------------|
| Client                 | browser            | Moonlight app   | **browser (Chrome)** |
| Capture                | CPU (Xvnc)         | GPU (X11 grab)  | **GPU (DMABuf)**  |
| Video encode           | CPU (Tight)        | GPU (VA-API)    | **GPU (VA-API)**  |
| Input injection        | XTEST → container X| `/dev/uinput` (global) | **data channel → Wayland (no uinput)** |
| Safe on a desktop host | ✅                 | ❌ headless-only | **✅**            |
| Multibox               | ✅                 | ❌ (uinput)      | **✅**            |

Like Sunshine it GPU-encodes; like the VNC backends it stays in the browser and is
input-safe — **no `/dev/uinput`**, so no host-pointer hijack.

## Architecture

```
waylanddisplaysrc   headless Smithay compositor on /dev/dri/renderD128 (NO DRM
  │                 master), creates the Wayland socket, emits DMABuf frames
  └─ cage (nested wlroots + XWayland) → Ankama Launcher → Dofus (native GPU, no VGL)
GStreamer pipeline (backends/webrtc/streamer.sh):
  waylanddisplaysrc ! video/x-raw,WxH,FPS
    ! queue ! vapostproc ! videoconvert ! video/x-raw,format=NV12   (GPU convert)
    ! queue ! webrtcsink (video-caps=video/x-h264 → vah264enc, VA-API GPU encode)
  pulsesrc dofus_null.monitor ! audioconvert ! audioresample ! 48k/2ch ! webrtcsink
Input: browser → webrtcsink data channel → GstNavigation → waylanddisplaysrc
       → Wayland virtual input (NO uinput)
```

Supervisor programs (`backends/webrtc/supervisor/*.conf`): `audio` (PulseAudio +
`dofus_null` sink), `signalling` (`gst-webrtc-signalling-server` on `SIGNAL_PORT`),
`webserver` (Python static server for the browser client, basic auth on
`VNC_PORT`), `session` (cage + launcher), `streamer` (the pipeline above).

Browser flow: open `http://<host>:VNC_PORT/`, log in `dofus` / `VNC_PASSWORD`. The
client (`backends/webrtc/web/index.html`, built on the official **gstwebrtc-api**)
auto-subscribes to the `dofus` producer, renders it full-bleed, and attaches the
`RemoteController` to the `<video>` so mouse + keyboard flow over the data channel.
Click the image to capture input; double-click for fullscreen.

## Setup

`./setup.sh` lists `webrtc` automatically. It needs `/dev/dri` + the `video`/
`render` groups (every backend already gets these). No `/dev/uinput`, no host
input bind.

**Networking: BRIDGED, not host.** `network_mode: host` makes ICE *slow* on a
desktop: libnice then sees every host interface and webrtcsink advertises
Tailscale/IPv6/link-local candidates that the browser tries first and waits to
time out before falling back — "negotiating" hangs for tens of seconds. Bridged
gives the container one `172.x` IP that a same-host browser reaches directly (the
Docker bridge is routable from the host, so media UDP needs no port publishing);
with STUN off that's just one or two host candidates → near-instant ICE. Only the
web (`VNC_PORT`) and signalling (`SIGNAL_PORT`) ports are published. For a
REMOTE/NAT browser, publish the media ports and set `WEBRTC_STUN`/TURN.

**First build is long** (~15 min): it compiles the Rust GStreamer plugins
(`gst-wayland-display`, `webrtcsink`, the signalling server) and the gstwebrtc-api
client. Subsequent builds are cached.

## Tuning

**In-browser quality panel (gear icon, top-right).** The WebRTC analogue of the
VNC video panel: sliders for **Bitrate** (Mbps), **Resolution**, and **FPS**.
"Apply" POSTs to `/api/quality` (in `webserver.py`), which writes overrides under
`~/.webrtc/{bitrate,resolution,fps}` and restarts the `streamer` program; the
stream re-negotiates in ~1–2 s and the client auto-reconnects (like the VNC
resolution picker). Fewer pixels = much smoother; higher bitrate = sharper/heavier.
Webrtcsink (via `gst-launch`) can't change encoder bitrate live, hence the brief
restart rather than a no-reconnect slider.

Env defaults (overridden by the panel):
- `RESOLUTION` (default `1920x1080`), `FRAMERATE` (60).
- `WEBRTC_BITRATE` (kbps, default 20000) — pinned to start/min/max-bitrate on
  webrtcsink (no `rtpgccbwe` congestion control element, so the encoder runs at
  this fixed rate; **must be set or it defaults to webrtcsink's 2 Mbps**).
- `WEBRTC_ENCODER` (default `vah264enc`).
- `WEBRTC_STUN` (default empty = STUN off for same-host/LAN; set
  `stun://host:port` for a remote/NAT client).
- `SIGNAL_PORT` (default 8443, per-instance offset like the other ports).
- The supervisor socket is `0770 root:dofus` so `webserver.py` (runs as `dofus`)
  can `supervisorctl restart streamer`.

## Gotchas / hard-won lessons

- **libwayland ≥ 1.23**: 24.04 ships 1.22; `waylanddisplaysrc` needs
  `wl_client_set_max_buffer_size`. The Dockerfile builds 1.23.1 over the system lib.
- **gst-plugins-rs 0.14, not 0.13**: 0.13's `webrtcsink` **crashes (GLib bad
  alloc) when a producer carries BOTH video and audio** — a codec-discovery race.
  Fixed in 0.14. (0.14 needs only GStreamer ≥ 1.22, builds against the system 1.24.)
- **Don't force `vapostproc ! video/x-raw,format=NV12`** — a *direct* VA NV12
  download pool races webrtcsink's discovery and crashes at 1080p60 with audio
  (on 0.13 **and** 0.14). Route the NV12 convert through `videoconvert`
  (`vapostproc ! videoconvert ! NV12`) — same cost, stable. webrtcsink can't take
  VAMemory anyway (system/GL only), so one readback+convert is unavoidable; capture
  and encode still run on the GPU.
- **Don't force `memory:DMABuf` caps** on the source — the `DMA_DRM` video-meta
  path is buggy (`not-negotiated`). Let `vapostproc` auto-import the DMABuf.
- **cage, not gamescope** — gamescope isn't packaged on 24.04; cage is the minimal
  wlroots single-app compositor with XWayland.
- **PulseAudio, not PipeWire** — PipeWire needs a dbus session/logind seat and
  crashes in this bare container. The `audio` program runs plain PulseAudio + a
  `dofus_null` null sink (mirrors the debian image).
- **Chrome over Firefox** — Firefox H.264 WebRTC decode stutters.
- **Autoplay**: a video WITH AUDIO won't auto-play until the user interacts. The
  client shows a "▶ Click to start" overlay and starts on the first click — without
  it the stream connects (in ~60 ms) but the `<video>` never starts and it *looks*
  stuck on "negotiating".
- **Input needs `enable-control-data-channel=true`** (NOT just
  `enable-data-channel-navigation`). The gstwebrtc-api browser client sends
  mouse/keyboard as ControlRequests on the **`"control"`** data channel and only
  builds its RemoteController when it receives a `"control"` channel;
  `enable-data-channel-navigation` alone creates an **`"input"`** channel the
  browser never uses. webrtcsink's `handle_control_event` pushes those as
  GstNavigation upstream → `waylanddisplaysrc` (which handles `NavigationEvent`) →
  compositor → XWayland → game.
- **Bitrate / blocky video**: never pass an EMPTY `stun-server=` — gst-launch
  re-parses the concatenated args and the empty value swallows the next property,
  so `start-bitrate` was lost and the encoder fell back to its ~2 Mbps default.
  webrtcsink's `configure_encoder()` applies `start-bitrate` to the encoder
  unconditionally (no congestion-control element needed), so just omit `stun-server`
  when empty (default STUN is harmless on host-net) and the quality knob works.
- **Clipboard (host → remote)**: webrtcsink has no clipboard sync. The 📋 button /
  Ctrl+Shift+V reads the host clipboard and POSTs to `/api/paste` in `webserver.py`,
  which runs `xdotool type` into the focused window on the session's X display
  (`XWAYLAND_DISPLAY_NUM`, default `:71`). Click the target field first.
- **ICE is fast (~60 ms on host-net)** — earlier "slow/stuck negotiating" was never
  the network; it was a stale-producer client bug, missing no-cache headers, and the
  autoplay block. The in-page log panel (bottom-left) shows every stage.
- **Xwayland-rootful, NOT cage, for the launcher** — cage runs simple X apps
  (glxgears) fine but **segfaults** on the Electron Ankama launcher ("failed to
  read Wayland events: Broken pipe" + coredump). `session.sh` instead runs
  `Xwayland -fullscreen` (rootful) as a single smithay client + openbox + launcher
  — the proven debian X11 model. Pick a HIGH X display number (default `:71`):
  under `network_mode: host` the X11 ABSTRACT sockets are shared with the host, so
  `:0`/`:1` collide with the desktop.
- **Force the launcher onto X11** — `launcher.sh` unsets `WAYLAND_DISPLAY` and sets
  `GDK_BACKEND=x11` + `--ozone-platform=x11`, else Electron tries Wayland.
- **Wait for `dofus_null.monitor`, not just the Pulse server** — audio + video share
  one pipeline, so if `pulsesrc` starts before the sink exists ("No such entity")
  the WHOLE streamer dies and takes the compositor down. `streamer.sh` waits for the
  monitor source specifically.
- **gstwebrtc-api 3.0.0 renamed `registerProducersListener` → `registerPeerListener`**
  (it's the 0.14 client). The web client uses the new name; the old name throws and
  the page hangs on "waiting for the stream".
- **session.sh probes for the LIVE wayland socket** — a crashed/restarted streamer
  leaves a stale `wayland-0` whose file exists but refuses connections; picking the
  first by name makes cage/Xwayland fail. Probe each and use the one that accepts.

## Status

Verified headless on the RX 6950 XT: image builds; all five supervisor programs
run stably; `vah264enc` binds the AMD GPU; the `dofus` producer registers with the
signalling server; the authed web client + gstwebrtc-api are served. **Still to
confirm by actually playing in Chrome:** end-to-end video/input into the game and
latency vs. TigerVNC.
