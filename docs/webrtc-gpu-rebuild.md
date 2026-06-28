# WebRTC GPU-native rebuild — progress & handoff

> **STATUS (2026-06-28): COMPLETE & WORKING in-browser.** Confirmed end-to-end in
> Chrome on the RX 6950 XT: GPU-encoded video, mouse/keyboard input, audio, and
> host→remote clipboard paste. The user-facing reference is **`docs/webrtc.md`** —
> read that first (it has the autoplay / input-control-channel / bitrate / clipboard
> gotchas that the browser testing surfaced). This file is the blow-by-blow build
> log; the stage notes below are historical.

Living doc for the from-scratch GPU-native `webrtc` backend that targets **smooth
1080p60 in a browser**. Approved plan also at
`~/.claude/plans/rustling-swimming-reef.md`.

## Goal & constraints
- Smooth **1080p60** browser stream by keeping every frame on the GPU end-to-end
  (zero CPU copies) — the old Selkies `webrtc` capped ~20fps because its
  `ximagesrc`/VirtualGL capture is CPU-bound.
- **Must NOT change `sunshine` or the VNC backends.** Achieved by giving this
  backend its **own image** (`backends/webrtc/Dockerfile`, `ubuntu:24.04`) + its own
  scripts. The `debian:12` image and its scripts stay byte-for-byte.
- Keep "safe on a desktop host": input goes through the Wayland compositor
  (GStreamer structures), **not uinput** — so no Sunshine-style host-input leak.

## Architecture (games-on-whales/Wolf foundation, browser transport)
```
gst-wayland-display  → waylanddisplaysrc  (Smithay micro-compositor, HEADLESS on
  /dev/dri/renderD128, NO DRM master, emits DMABuf zero-copy frames)
   └─ cage (nested wlroots, XWayland)  → Ankama Launcher + Dofus (X11, native GPU)
GStreamer: waylanddisplaysrc ! 'video/x-raw(memory:DMABuf),W,H,fps'
           ! vapostproc ! 'video/x-raw(memory:VAMemory),format=NV12'
           ! vah264enc ! webrtcsink         (webrtcsink = browser + signalling + input)
Input: browser → webrtcsink data channel → GStreamer structure (e.g.
       MouseMoveRelative) → waylanddisplaysrc → Wayland virtual input (no uinput)
```

## Stages
0. **Scaffold separate image + isolation** — *in progress* (image builds; fixing
   libwayland). New `ubuntu:24.04` image, own entrypoint, per-backend image select.
1. **Headless GPU Wayland desktop + Dofus** — waylanddisplaysrc + cage + launcher
   + Dofus rendering on GPU; verify `waylanddisplaysrc ! … ! fakesink` makes frames.
2. **1080p60 video to browser** — add `webrtcsink` (build from gst-plugins-rs via
   cargo cinstall; NOT in apt). `waylanddisplaysrc ! vapostproc ! vah264enc !
   webrtcsink`. Verify smooth 60fps + low CPU.
3. **Browser input** — webrtcsink data-channel navigation → waylanddisplaysrc
   input structures. Verify mouse+keyboard play Dofus.
4. **Audio + quality** — PipeWire audio → webrtcsink; bitrate/quality controls; auth.
5. **Integration + docs** — `setup.sh`/compose per-backend image selection;
   confirm tigervnc/sunshine still build & run unchanged.

## Current state (Stage 0, ~90% — ONE blocker)
- Files written: `backends/webrtc/Dockerfile`; `backends/webrtc/{entrypoint,streamer,
  session,launcher}.sh`, `backends/webrtc/supervisord.conf`,
  `backends/webrtc/supervisor/{streamer,session}.conf`.
- Image **`dofus-webrtc:dev` builds (4.53 GB)**. Verified inside it (with
  `--device /dev/dri`): `cage` OK, `Xwayland` OK, `dofus` user uid 1000 OK, `zaap`
  OK, **`vah264enc` + `vapostproc` OK**, `vainfo` shows `VAProfileH264High:
  EncSlice` on the RX 6950 XT. The encode path is solid.
- **BLOCKER:** `waylanddisplaysrc` won't load:
  `undefined symbol: wl_client_set_max_buffer_size`. That symbol needs
  **libwayland ≥ 1.23**; Ubuntu 24.04 ships **1.22.0**.

## NEXT STEP (do this first on resume)
Add a libwayland 1.23.1 build to `backends/webrtc/Dockerfile`, inserted **between the
Rust/cargo-c layer (ends line ~109) and the gst-wayland-display build (line ~111)**,
then rebuild. Verified-working source URL (HTTP 200):
`https://gitlab.freedesktop.org/wayland/wayland/-/releases/1.23.1/downloads/wayland-1.23.1.tar.xz`

```dockerfile
# libwayland >= 1.23 (24.04 ships 1.22.0; smithay/gst-wayland-display needs
# wl_client_set_max_buffer_size at runtime). Build over the system lib — ABI is
# additive so mesa/cage/weston stay happy. MUST precede the gst-wayland-display build.
ARG WAYLAND_VERSION=1.23.1
RUN apt-get update && apt-get install -y --no-install-recommends \
        meson ninja-build libffi-dev libexpat1-dev libxml2-dev \
    && curl -fsSL "https://gitlab.freedesktop.org/wayland/wayland/-/releases/${WAYLAND_VERSION}/downloads/wayland-${WAYLAND_VERSION}.tar.xz" -o /tmp/wl.tar.xz \
    && mkdir -p /tmp/wl && tar -xf /tmp/wl.tar.xz -C /tmp/wl --strip-components=1 \
    && cd /tmp/wl && meson setup build --prefix=/usr -Ddocumentation=false -Dtests=false \
    && ninja -C build install && ldconfig \
    && rm -rf /tmp/wl /tmp/wl.tar.xz /var/lib/apt/lists/*
```
Then: rebuild, and re-run the plugin check (below). When `waylanddisplaysrc: OK`,
Stage 0 is done → move to Stage 1 (run with a test app, e.g. `WEBRTC_TEST_APP=vkcube`,
and confirm `waylanddisplaysrc ! … ! fakesink` produces frames at 60fps).

## Build & test commands (run on the host; Bash tool uses the host's Docker)
```bash
# Build (Rust+apt layers cache; first build ~10–15 min)
docker build -f backends/webrtc/Dockerfile -t dofus-webrtc:dev .

# Inspect plugin/components (ENTRYPOINT runs supervisord, so override it):
docker run --rm --device /dev/dri --entrypoint bash dofus-webrtc:dev -lc '
  gst-inspect-1.0 waylanddisplaysrc >/dev/null 2>&1 && echo waylanddisplaysrc OK || echo FAIL
  gst-inspect-1.0 vah264enc >/dev/null 2>&1 && echo vah264enc OK || echo MISSING'

# Stage 1 smoke (needs the GPU): run the streamer with a test app instead of Dofus
#   -e WEBRTC_TEST_APP=vkcube  (or glxgears)   and watch /var/log/supervisor/streamer.log
```

## Gotchas already solved (don't repeat)
- **gamescope is NOT in ubuntu:24.04** → use **`cage`** (packaged; single-app
  wlroots compositor + XWayland; nests via wlroots wayland backend when
  WAYLAND_DISPLAY is set; `cage -d -- <app>`).
- **`chromium-browser` on 24.04 is a snap stub** → can't apt-install in a container.
  Launcher login browser is DEFERRED (add a non-snap chromium .deb later for Stage 1b/4).
- **`gstreamer1.0-vaapi` is superseded** → the `va` plugin (`vah264enc`/`vapostproc`)
  comes from **`gstreamer1.0-plugins-bad`**. NOTE: `va` elements only register when
  `/dev/dri` is present at scan time → `gst-inspect` shows them MISSING without GPU
  passthrough (false alarm).
- **ubuntu:24.04 has a default `ubuntu` user at uid/gid 1000** → `userdel -r ubuntu;
  groupdel ubuntu` before creating `dofus` at 1000 (done in Dockerfile).
- **cargo-c needs `libssl-dev`** (openssl-sys). (added)
- **gst-wayland-display**: default branch `stable`; `cargo cinstall --prefix=/usr/local`;
  needs GStreamer 1.24 + Rust 1.88 (edition 2024, via rustup); installs to
  `/usr/local/lib/x86_64-linux-gnu/gstreamer-1.0/libgstwaylanddisplaysrc.so`.
- Container ENTRYPOINT runs supervisord; one-off commands need `--entrypoint bash`.
- streamer needs `--device /dev/dri` or it crash-loops ("render node present: NO").

## Still-open design questions (later stages)
- **Stage 2 webrtcsink**: build `gst-plugin-webrtc` (gst-plugins-rs) via cargo
  cinstall; needs a signalling server + web client (gstwebrtc-api). Pin the
  gst-plugins-rs branch to match GStreamer 1.24.
- **Stage 3 input**: map webrtcsink's data-channel navigation events →
  `waylanddisplaysrc` GStreamer input structures (`MouseMoveRelative`, etc. — see
  Wolf `gst-wayland-display.cpp`). May "just work" via GstNavigation propagation, or
  need a small bridge.
- **Compose/isolation**: webrtc service builds from `backends/webrtc/Dockerfile`; all
  other backends keep `build: .` (debian:12). Keep `network_mode: host` (WebRTC needs
  a direct media path) + `/dev/dri` + render group; NO uinput, NO host-input bind.
- Decide whether to retire `backends/selkies/` + the Selkies block in the debian
  Dockerfile (superseded) or keep as a fallback backend.
```
