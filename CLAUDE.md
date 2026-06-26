# CLAUDE.md — dofus-docker

Engineering context for this repo. The full narrative roadmap lives in
`opencode.md` (Spanish, phase-by-phase build log, ~1100 lines). This file is the
distilled, authoritative summary plus current state. When they disagree, trust
this file and the code.

## Purpose

Run the official **Ankama Launcher** (Electron) and **Dofus Unity** inside a
single Docker container, accessible from a **web browser** (no native client).
The desktop and game audio are streamed to the browser. Optional GPU
acceleration. Target host: Linux with an **AMD Radeon RX 6950 XT** (the
maintainer's machine); NVIDIA/Intel are documented but less tested.

The project's only goal is playing **Dofus** (Unity engine, `6000.3.3f1`).

## Graphics API — Dofus uses OpenGL, NOT Vulkan (verified 2026-06-26)

Confirmed from the live runtime log
(`~/.config/zaap/gamesLogs/dofus-dofus3/dofus.*.log`): Dofus on Linux creates an
**OpenGL 4.6 Core** device via Mesa/radeonsi — `OPENGL LOG: Creating OpenGL 4.6
graphics device`, `GLES: 0`, zero "vulkan" mentions. `boot.config` forces no API
and `zaap-start.sh` passes no `-force-vulkan`/`-force-glcore`.

**Consequence:** the prior migration to Xorg-dummy + x11vnc "for DRI3/Vulkan
support" was unnecessary. OpenGL is exactly what **VirtualGL** accelerates and
what **KasmVNC `-hw3d`** already accelerated on this GPU (roadmap Phase 5). Vulkan
presentation / "host holds DRM master" is a non-issue for this project.

## High-level architecture

```
supervisord (PID 1)
├── dbus            system bus
├── xorg            Xorg :N with the "dummy" driver (software framebuffer)   ── active video path
├── openbox         window manager on :N
├── x11vnc          scrapes :N, serves RFB on RFB_PORT
├── vnc-gateway     aiohttp on VNC_PORT: serves UI, proxies WS->RFB, proxies audio
├── audio-ws        ffmpeg captures PulseAudio sink -> PCM over WebSocket
├── audio-http      legacy ffmpeg -> MP3 over HTTP (/stream.mp3)
├── monitor         Flask psutil dashboard on :5000
└── launcher        Ankama Launcher (on-demand; autostart=false)
```

Browser flow: user opens `http://host:VNC_PORT/` → `backends/vnc/ui/index.html`
loads noVNC, connects `/websockify` (gateway proxies WebSocket ⇄ RFB TCP), and
optionally opens `/audio-ws` for native PCM audio.

## VNC backends (IMPORTANT — currently inconsistent)

There are **three** partially-present backends, the result of an in-progress
migration. Understand this before touching anything:

| Backend | Files | GPU for the game? | Status |
|---|---|---|---|
| **KasmVNC** (legacy) | `kasmvnc.conf`, `backends/vnc/kasmvnc/start.sh` | **Yes** — `-hw3d -drinode` DRI3, *verified* on the RX 6950 XT (roadmap Phase 5) | Works, selectable via `VNC_BACKEND=kasmvnc` |
| **TigerVNC** | `tigervnc.conf`, `backends/vnc/tigervnc/start.sh` | No — Xvnc is software-only unless VirtualGL is added | **Dead code** — never started by `entrypoint.sh` |
| **Xorg-dummy + x11vnc** | `start-xorg/x11vnc/openbox.sh` | Via VirtualGL (`vglrun`); Vulkan presentation unresolved | **Active default**, was the "black/squared" bug (now fixed) |

`entrypoint.sh` logic: `VNC_BACKEND=kasmvnc` → KasmVNC path; **anything else**
(including the misleading default `tigervnc` and `.env`'s `native`) → the
Xorg-dummy + x11vnc path. So TigerVNC and `backends/vnc/backend.sh` are orphaned.

`VNC_BACKEND` default is inconsistent across files: `entrypoint.sh`/`docker-compose.yml`
say `tigervnc`, `.env` says `native`, `backend.sh`/`kasmvnc/start.sh` say `kasmvnc`.

### Decision (per maintainer, 2026-06-26)
- **Keep TigerVNC** (do not delete it).
- Goal is **best performance with GPU acceleration**, browser-based.
- **Recommendation (Claude):** the highest-confidence performant browser+GPU path
  for this hardware is **KasmVNC with `-hw3d`**, which the roadmap already verified
  rendering on the AMD GPU. TigerVNC+VirtualGL is a solid alternative but adds
  VirtualGL plumbing and still software-encodes the desktop. The current
  x11vnc+Xorg-dummy default is the weakest (heavy scraping + Vulkan unresolved).
  Any backend re-default + GPU wiring **must be tested on the maintainer's GPU** —
  it cannot be validated in the dev sandbox.

## Key paths

- `Dockerfile` — `debian:12-slim`; installs X/VNC stack, Mesa, VirtualGL, KasmVNC,
  TigerVNC, noVNC (downloaded), Python deps, extracts the Ankama AppImage to
  `/opt/ankama-launcher-extracted`.
- `entrypoint.sh` — exports env, maps UID/GID, toggles supervisor programs by
  `VNC_BACKEND`, `exec supervisord -n`.
- `scripts/` — start wrappers + `scripts/supervisor/*.conf` (one program each).
- `backends/vnc/` — `gateway/gateway.py` (aiohttp gateway), `audio/` (pulse +
  ws/http audio), `ui/index.html` (noVNC + audio client), per-backend `start.sh`.
- `monitor/` — Flask resource dashboard.

## Environment variables (see `.env.example`)

`RESOLUTION`, `DISPLAY_NUM`, `VNC_PORT` (8080), `VNC_PASSWORD`, `VNC_BACKEND`,
`RFB_PORT` (default 5900+DISPLAY_NUM), `KASM_INTERNAL_PORT` (8081),
`AUDIO_PORT` (3000), `AUDIO_WS_PORT` (3001), `AUDIO_SAMPLE_RATE`, `AUDIO_BITRATE`,
`USER_ID`/`GROUP_ID` (host UID mapping for the `dofus` user), `ENABLE_GPU`
(`auto`/`true`/`amd`/`intel`/`nvidia`/`false`).

## Conventions / gotchas

- Auth: for non-KasmVNC backends the **gateway** does HTTP Basic Auth (`dofus` /
  `VNC_PASSWORD`); the RFB connection itself uses SecurityTypes None.
- The dummy Xorg driver **needs an explicit `Modeline`** matching the virtual
  framebuffer, or it falls back to a small mode and VNC shows a small image on a
  black field. `start-xorg.sh` now generates one via `cvt`.
- Electron flags: launcher runs `--no-sandbox --disable-gpu --single-process`.
  `--single-process` is a known-unstable workaround for supervisor restart
  detection — flagged for replacement (maintainer agreed to investigate). The
  game's GPU accel is meant to come from wrapping the game binary with `vglrun`.
- GPU device access needs the container user in the host's `video`/`render`
  groups — `docker-compose.yml` hardcodes host GIDs `983`/`987` (RX 6950 XT host)
  and adds `SYS_ADMIN`/`SYS_RAWIO` caps. **Not portable** — adjust per host.
- Chromium/launcher require `--no-sandbox` in Docker; `/usr/local/bin/chromium`
  is a wrapper that adds it.
- CI: `.github/workflows/docker-build.yml` builds, smoke-tests, and pushes to
  Docker Hub (needs `DOCKERHUB_USERNAME`/`DOCKERHUB_TOKEN` secrets).

## Bugs found & fixed (this review, 2026-06-26)

- **Black/squared video** (`start-xorg.sh`): dummy Xorg had no Monitor/Modeline,
  so the visible mode was smaller than the virtual framebuffer. Fixed with a
  generated `cvt` modeline. — commit `af6c86d`
- **`http_audio.py` NameError**: used `PULSE_SINK_NAME` without importing it →
  the legacy MP3 streamer thread crashed. — commit `3f9a687`
- **`DISPLAY_NUM` ignored**: active video path hardcoded `:0` while `.env` set
  `DISPLAY_NUM=1`. Scripts/confs now honor the variable. — commit `3f9a687`
- **Hardcoded UID 1000** in `ankama-launcher.sh`/`launcher.conf`: now derived
  from `USER_ID`. — commit `3f9a687`
- Removed duplicated `-noshm` flag in `start-x11vnc.sh`.

## Known open issues / cleanup backlog

- Backend layer inconsistency (see table above): orphaned TigerVNC + `backend.sh`,
  mismatched `VNC_BACKEND` defaults. Decide a single default + wire GPU.
- ~~Vulkan presentation unresolved~~ — moot: Dofus uses OpenGL (see above). The
  GPU route is OpenGL via VirtualGL or KasmVNC-hw3d. Recommend re-defaulting to
  KasmVNC-hw3d (proven on this GPU) and dropping the x11vnc+dummy experiment.
- `--single-process` Electron flag — replace with proper supervision.

## Working in this repo

- Build/run: `docker compose build && docker compose up -d`; after Dockerfile
  changes use `--no-cache`. Web UI at `http://localhost:8080`.
- Inspect services: `docker exec dofus supervisorctl status`.
- This is a solo project; commits go straight to `main`. End commit messages with
  the `Co-Authored-By` trailer.
