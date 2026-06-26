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

Default backend (`VNC_BACKEND=tigervnc`):
```
supervisord (PID 1)
├── dbus            system bus
├── tigervnc        Xvnc :N + openbox-session; serves RFB on RFB_PORT   ── active video path
├── vnc-gateway     aiohttp on VNC_PORT: serves UI, proxies WS->RFB, proxies audio
├── audio-ws        ffmpeg captures PulseAudio sink -> PCM over WebSocket
├── audio-http      legacy ffmpeg -> MP3 over HTTP (/stream.mp3)
├── monitor         Flask psutil dashboard on :5000
└── launcher        Ankama Launcher (autostarts at boot; game wrapped in vglrun for GPU)
```
(`xorg`/`x11vnc`/`openbox` programs are used only by the experimental `x11vnc`
backend; `kasmvnc` is used only by the `kasmvnc` backend.)

Browser flow: user opens `http://host:VNC_PORT/` → `backends/vnc/ui/index.html`
loads noVNC, connects `/websockify` (gateway proxies WebSocket ⇄ RFB TCP), and
optionally opens `/audio-ws` for native PCM audio.

## Setup / backend selection

`./setup.sh` is the entry point: it lists backends from `backends/registry/*.env`,
asks for backend + resolution + password, auto-detects host GPU/group-GIDs/uinput,
writes `.env`, and generates `docker-compose.override.yml` (gitignored, host-specific).
`docker-compose.yml` is a **pure template** — no host-specific values; the override
supplies `/dev/dri`, group GIDs, NVIDIA `deploy`, and `/dev/uinput` (sunshine).

## VNC backends (layered / registry-driven)

Backends are **pluggable**: each is declared in `backends/registry/<name>.env`
(`DESC`, `CLIENT`, `PROGRAMS`). `entrypoint.sh` is backend-agnostic — it sources the
selected manifest, disables all togglable supervisor programs, then enables that
backend's `PROGRAMS`. Core programs (dbus, pulseaudio, monitor, launcher) are always
on. **Adding a backend = drop a registry `.env` + its supervisor conf + scripts; no
entrypoint edits.** Aliases: `native`/`xorg`→`x11vnc`, `moonlight`→`sunshine`;
unknown→`tigervnc`.

| Backend (`VNC_BACKEND`) | Client | Files | GPU for the game | Status |
|---|---|---|---|---|
| **`tigervnc`** (DEFAULT) | browser | `tigervnc.conf`, `backends/vnc/tigervnc/start.sh` | **Yes — via VirtualGL** (`vglrun -d egl0`, OpenGL) | Active default; crisp Tight encoding |
| **`kasmvnc`** | browser | `kasmvnc.conf`, `backends/vnc/kasmvnc/start.sh` | Yes — `-hw3d` DRI3 | Own web UI on `VNC_PORT` (no gateway); lossy |
| **`x11vnc`** / `native` | browser | `start-xorg/x11vnc/openbox.sh` | Via VirtualGL | Experimental (was the fixed "black/squared" path) |
| **`sunshine`** | **Moonlight app** | `sunshine.conf`, `backends/sunshine/` | Via VirtualGL; **GPU-encoded stream** (VA-API) | GPU H.264/HEVC, low latency. UNTESTED — see below |

How it fits together for `tigervnc`: TigerVNC runs its own `Xvnc` + `openbox-session`
and serves RFB on `RFB_PORT`; the **gateway** (`vnc-gateway`) serves the web UI on
`VNC_PORT` and proxies `/websockify` ⇄ RFB. The game gets the GPU via **VirtualGL**,
which interposes its OpenGL calls onto the EGL render node — independent of the
(software) Xvnc display. `kasmvnc` bypasses the gateway and serves directly.

`sunshine` reuses the shared **Xorg-dummy + openbox + launcher** (game via VirtualGL)
and captures that X11 display, encoding it on the **GPU (VA-API)** and streaming via
the Moonlight protocol — no browser, no gateway. `entrypoint.sh` enables
xorg+openbox+sunshine and disables the VNC gateway/audio servers (Sunshine does its
own audio capture from `dofus_null`). Audio: a dedicated `pulseaudio` supervisor
program (`scripts/start-pulse.sh`) now starts PulseAudio + the `dofus_null` sink for
**all** backends; the VNC audio servers reuse it instead of starting their own.

### Sunshine — VA-API GPU encode CONFIRMED on RX 6950 XT (2026-06-26)
Sunshine starts and uses the AMD GPU: `h264_vaapi` + `hevc_vaapi` via Mesa VA-API,
X11 screencast. Notes:
- **Version pin:** `debian:12-slim` (bookworm) base → must use Sunshine
  `v2025.628.4510` (last release with a bookworm `.deb`; newer = trixie/Ubuntu only).
  See `SUNSHINE_VERSION` in the Dockerfile. To use newer Sunshine, bump base to
  `debian:13`.
- Benign log noise (ignore): AV1 encode unsupported on navi21; libayatana tray
  "session bus / AT_SECURE" (binary has file caps); "Failed to create client:
  Daemon not running" first-run message.
- Remaining manual steps (one-time): `sudo modprobe uinput` on the host (input);
  set admin creds at `https://<host>:47990`; pair Moonlight via PIN.
- GPU/device passthrough comes from `docker-compose.override.yml` (gitignored):
  `/dev/dri` + `/dev/uinput` + group GIDs video/render/input.

### Decision (maintainer, 2026-06-26) — IMPLEMENTED
- **Default = TigerVNC + VirtualGL.** Chosen because the maintainer finds KasmVNC's
  lossy encoding too pixelated/blurry; TigerVNC stays crisp. Since Dofus is OpenGL
  (not Vulkan), VirtualGL cleanly provides GPU acceleration — the classic
  TigerVNC/TurboVNC + VirtualGL combo.
- KasmVNC (`-hw3d`) and x11vnc remain selectable.
- **Still needs on-GPU testing:** VirtualGL `vglrun -d egl0` GPU rendering and
  in-game FPS can only be validated on the maintainer's RX 6950 XT, not in the dev
  sandbox. If `-d egl0` doesn't bind the device, try a different EGL device index.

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
- Electron flags: launcher runs `--no-sandbox --disable-setuid-sandbox
  --disable-dev-shm-usage --disable-gpu`. **Do not add `--single-process`** — it
  crashes the launcher right after the main window opens (supervisor then marks it
  FATAL "Exited too quickly"). The launcher uses `--disable-gpu`; the game's GPU
  accel comes from wrapping the game (via the launcher) with `vglrun`.
- GPU device access needs the container user in the host's `video`/`render`
  groups — `docker-compose.yml` hardcodes host GIDs `983`/`987` (RX 6950 XT host)
  and adds `SYS_ADMIN`/`SYS_RAWIO` caps. **Not portable** — adjust per host.
- Chromium/launcher require `--no-sandbox` in Docker; `/usr/local/bin/chromium`
  is a wrapper that adds it and strips inherited VirtualGL `LD_PRELOAD`.
- Launcher login (OAuth/2FA/captcha) opens an external URL via `xdg-open`.
  `ankama-launcher.sh` must export `BROWSER=/usr/local/bin/chromium` and write
  `~/.config/mimeapps.list` mapping http(s) → `chromium.desktop`, or the login
  button does nothing (no browser opens).
- Chromium profile lock: `~/.config/chromium/Singleton*` is keyed to the
  container hostname (changes every run) and lives in the persisted volume, so it
  blocks Chromium after a rebuild ("profile in use by another computer").
  `entrypoint.sh` deletes it at boot.
- Live video tuning: the web UI "Video" panel changes noVNC `qualityLevel`
  (default 5), `compressionLevel`, and `scaleViewport` at runtime (no
  reconnect/rebuild), persisted in `localStorage`. Higher quality = crisper but
  heavier/choppier. Fewer pixels = much smoother (the dominant factor).
- Resolution: the desktop is **locked** to the server resolution
  (`rfb.resizeSession = false`); "scale to window" only controls fit vs 1:1. The
  Video panel's resolution picker POSTs to the gateway `/api/resolution`, which
  writes `/home/dofus/.vnc/resolution` (read by `tigervnc/start.sh`, overrides
  `RESOLUTION`) and restarts the display via `supervisorctl` (the supervisor
  socket is `0770 root:dofus` so the gateway can do this). Browser reconnects
  after ~6 s. Works for the tigervnc/kasmvnc backends.
- Debug HUD: the web UI has a perf overlay (toolbar "Debug" button or
  Ctrl+Shift+D) showing browser paint fps, VNC KB/s + msg/s, framebuffer size,
  audio KB/s, audio buffer ms, and cumulative underruns. Use it to localize chop:
  low VNC msg/s = server-side encode/render bottleneck; low browser paint fps =
  client GPU/CPU; growing underruns = audio starvation.
- Framerate: capped via `VGL_FPS` (default 60). Without it VirtualGL frame-spoils
  to the GPU's uncapped rate → jittery framerate. Tunable from the Video panel
  ("Máx. FPS del juego" → `/api/fps` → writes `/home/dofus/.vnc/vgl_fps`, read by
  `ankama-launcher.sh`, restarts only the launcher), or via the `VGL_FPS` env.
  NOTE: the HUD "browser paint" line is the *monitor refresh rate* (rAF), not the
  game/VNC frame rate — the real frame cap is `VGL_FPS`.
- Audio smoothness vs latency: crackle = underruns. Buffers are deliberately not
  ultra-low-latency — PulseAudio `default-fragments=4`/`fragment-size-msec=25`
  (~100 ms; in `pulse.py` and the Dockerfile `daemon.conf`) and the browser
  AudioWorklet pre-buffers ~120 ms with a ~1.5 s ring (`ui/index.html`). On
  underrun the worklet re-buffers (one short gap) instead of crackling.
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

- VirtualGL GPU path is wired but **untested on real hardware** — verify
  `vglrun -d egl0` actually renders Dofus on the GPU (check the game log's
  `Renderer:` line shows the AMD GPU when run in-container) and measure FPS.
- `backends/vnc/backend.sh` is still orphaned (supervisor calls programs directly).
  Harmless; clean up or wire it into the backend interface later.
- `scripts/wrap-launcher.py` is now unused (launcher execs zaap directly).

## Roadmap / future work (from opencode.md "TODO")

- **Sunshine + Moonlight backend** — replace/augment VNC with Sunshine, which
  GPU-encodes the session (NVENC/AMF/VA-API) for low latency. Needs the Moonlight
  client (not a browser). The real ceiling-breaker for smooth gameplay.
- **WebRTC backend** — browser-based GPU-encoded streaming (e.g. Selkies-GStreamer
  style): smooth *and* stays in the browser. Bigger build than Sunshine.
- **Software-rendering performance** — make it playable without a GPU
  (swiftshader/llvmpipe/VA-API tuning).
- **ARM64 via box64** (low priority) — run on Raspberry Pi / Radxa O6N / Apple
  Silicon by emulating the x86_64 launcher + Dofus. Needs multi-arch Dockerfile.
  NOTE: opencode.md frames this around routing Dofus's *Vulkan* to the native GPU,
  but Dofus on Linux uses **OpenGL** (verified) — so the GL/box64 path applies.
- **Layered architecture refactor** — common `Backend { start, stop, healthcheck,
  config }` interface so Core (launcher/X11/audio/GPU/monitor) is backend-agnostic
  and switching backends is one env var. (`backends/vnc/backend.sh` is a stub
  toward this; currently orphaned.) Proposed tree: `core/` + `backends/{tigervnc,
  kasmvnc,sunshine,webrtc}/` + `config/ scripts/ docker/ docs/`.

## Working in this repo

- First-time / backend change: `./setup.sh` (writes `.env` + override), or edit
  `.env` directly. Build/run: `docker compose up -d --build`; after big Dockerfile
  changes use `--no-cache`. Web UI at `http://localhost:8080` (browser backends).
- Inspect services: `docker exec dofus supervisorctl status`.
- This is a solo project; commits go straight to `main`. End commit messages with
  the `Co-Authored-By` trailer.
