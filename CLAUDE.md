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
asks for backend + resolution + password + **instance name/index**, auto-detects host
GPU/group-GIDs/uinput, writes `.env`, and generates `docker-compose.override.yml`
(gitignored, host-specific). `docker-compose.yml` is a **pure template** — no
host-specific values; the override supplies `/dev/dri`, group GIDs, NVIDIA `deploy`,
`/dev/uinput` (sunshine), and the **computed Sunshine port block**.

### Multi-instance (Dofus multiboxing)

Run several copies as **separate compose projects** (each its own directory/clone +
`.env`). The values that would collide are all parameterized:
- `INSTANCE_NAME` → unique `container_name` (default `dofus`).
- `COMPOSE_PROJECT_NAME` → pinned in `.env` so every `docker compose` in that dir
  uses the same project → same auto-namespaced `dofus_home` volume (each instance
  keeps its own Ankama/account data; no extra config).
- Host ports offset by **instance index × 100**: `VNC_PORT`=8080+, `MONITOR_PORT`=5000+,
  `AUDIO_PORT`=3000+, `AUDIO_WS_PORT`=3001+, `SUNSHINE_PORT`=47989+. The monitor and
  Sunshine both read their port from env. Moonlight derives the rest from the base.
- **Browser backends (tigervnc/kasmvnc) multibox anywhere** — input goes only into
  that container's own Xvnc. **Sunshine multi-instance is headless-host-only** and its
  per-instance input isolation is an open problem (see uinput caveat below).
- **Launcher IPC collision (sunshine only):** the Ankama launcher's Zaap server binds
  **hardcoded** `127.0.0.1:26116`+`26117` (`ZAAP_PORT` only moves the *game's* `--port`,
  not the server — verified). Under `network_mode: host` every instance — and any
  **host-native** Ankama launcher — shares that loopback → `EADDRINUSE` → in-game
  "can't connect to the launcher." Fix = **`ZAAP_ISOLATE=1`**: run the launcher (+game)
  in a private netns via `pasta` so `localhost` is per-instance. Opt-in, default off,
  preflight-falls-back if pasta/`/dev/net/tun`/caps are missing (never breaks the
  single-instance or VNC paths). Full **input** isolation is still blocked upstream
  (Sunshine has no `UNIQ` env — LizardByte#793). See `docs/multi-instance-sunshine.md`.
- **Sunshine audio:** `audio_sink = dofus_null` makes Sunshine's recorder capture
  `dofus_null.monitor` — verified live (the `sunshine-record` source-output reads it,
  and a tone played into `dofus_null` is heard in Moonlight). So the game stays pinned
  to `dofus_null` for ALL backends (`ankama-launcher.sh`). Sunshine ALSO creates
  `sink-sunshine-stereo` and makes it the PulseAudio *default* sink during a session,
  but it does NOT record that — a red herring; pinning the game off `dofus_null` breaks
  audio. "No audio" almost always = the game isn't actually running (launcher IPC).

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
| **`sunshine`** | **Moonlight app** | `sunshine.conf`, `backends/sunshine/` | Via VirtualGL; **GPU-encoded stream** (VA-API) | Video works; **input leaks to host — headless-host-only** (see below) |
| **`webrtc`** / `selkies` | browser (Chrome) | **separate image** `docker/webrtc/Dockerfile` + `backends/webrtc/` | **Native GPU** (gst-wayland-display + Xwayland-rootful, no VirtualGL); **GPU-encoded WebRTC** (VA-API vah264enc) | **REWRITTEN 2026-06-28, WORKING in-browser on RX 6950 XT** — GPU-native gst-wayland-display + webrtcsink (was Selkies); video + input + audio + clipboard paste. **Input via the `control` data channel → GstNavigation → waylanddisplaysrc → Xwayland (no uinput) → desktop-safe & multibox-safe.** See `docs/webrtc.md` |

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

### Sunshine — VA-API GPU encode works; INPUT leaks to the host (2026-06-27)
Video/encode is confirmed on the AMD GPU: `h264_vaapi` + `hevc_vaapi` via Mesa
VA-API, X11 screencast. **Input is the problem** (see the uinput caveat below).
Notes:
- **Version pin (input-critical):** Sunshine `v2025.122.141614` — the last
  **known-good** release for Moonlight mouse input. `v2025.628.4510` (the previous
  pin) introduced a pointer-coordinate scaling regression in
  `input.cpp::passthrough()` that confines/pins the cursor to a screen quadrant
  (**LizardByte/Sunshine#4273**, still OPEN as of 2026-06, no released fix, present
  in every release since). So bumping to "latest" does NOT fix it, and it's a code
  bug so `debian:13` wouldn't help either. `v2025.122.141614` still ships a
  bookworm `.deb`, so we stay on `debian:12-slim`. See `SUNSHINE_VERSION` in the
  Dockerfile.
- Benign log noise (ignore): AV1 encode unsupported on navi21; libayatana tray
  "session bus / AT_SECURE" (binary has file caps); "Failed to create client:
  Daemon not running" first-run message.
- Remaining manual steps (one-time): `sudo modprobe uinput` on the host (input);
  set admin creds at `https://<host>:$((SUNSHINE_PORT+1))`; pair Moonlight via PIN.
- GPU/device passthrough comes from `docker-compose.override.yml` (gitignored):
  `/dev/dri` + `/dev/uinput` + group GIDs video/render/input + the port block.
- Base port is `SUNSHINE_PORT` (default 47989); `backends/sunshine/start.sh` writes
  `port = $SUNSHINE_PORT` into the user conf each boot so it tracks the env.

#### Sunshine input — SOLVED, but HEADLESS-HOST-ONLY (2026-06-27)
`/dev/uinput` is **not namespaced** — it's a global host kernel device. The virtual
mouse/keyboard Sunshine creates register with the **host** kernel input subsystem, so on
a host running a desktop the **host X/Wayland also grabs them and the injected input
hijacks the real pointer** (observed: "can't click anywhere, even on the host"). That's
intrinsic and unavoidable on a desktop host → **Sunshine is headless-host-only.**

Getting Moonlight input to actually reach the *game in the container* needed a full
chain (all wired for `VNC_BACKEND=sunshine`, `sunshine_uinput=1` in setup.sh):
1. **`network_mode: host`** — THE non-obvious one. Kernel udev uevents are delivered
   **per network namespace**, so a bridged container's Xorg/udev NEVER see Sunshine's
   devices hot-plug. Host netns is the only reliable fix. (Published ports are then
   ignored; Sunshine binds host ports directly via `SUNSHINE_PORT`.)
2. **`xserver-xorg-input-libinput`** installed (Dockerfile) + Xorg `AutoAddDevices
   "true"` (start-xorg.sh, sunshine only) so Xorg attaches input devices.
3. **udevd running** (`start-xorg.sh` starts `systemd-udevd --daemon` + a `udevadm
   trigger` for the sunshine backend) so Xorg hot-plugs the devices.
4. **`usermod -aG input dofus`** (entrypoint, sunshine) — the durable uinput-access fix:
   the udevd we start re-applies the host rule that resets `/dev/uinput` to `0660
   root:input`, reverting any `chmod`, but group membership survives. NOTE: it's the
   **container's** `input` GID (e.g. 104), not the host's — a Docker `group_add` on the
   host input GID does NOT survive supervisor's `initgroups` drop to `dofus`.
5. **Device access**: override passes `/dev/uinput`, binds `/dev/input` (new evdev nodes
   appear there), and `device_cgroup_rules: 'c 13:* rmw'`.
Verified end-to-end: Xorg logs `Using input driver 'libinput' for 'Mouse passthrough
(absolute)'/'Keyboard passthrough'` and input drives the game.

- **TigerVNC/KasmVNC/x11vnc inject straight into the container's X display** and never
  touch host input — safe on a desktop host. This is why the default is, and stays,
  TigerVNC. ⚠ Binding `/dev/input` also exposes the host's real input devices to the
  container — another reason Sunshine is headless-only.
- Multi-instance Sunshine still needs per-instance input isolation (instance-A vs
  instance-B sharing the host seat) — the games-on-whales/Wolf problem, still open.

### WebRTC backend (Selkies-GStreamer) — SUPERSEDED 2026-06-28
> **This Selkies description is historical.** The `webrtc` backend was rewritten
> as a GPU-native gst-wayland-display + webrtcsink pipeline in its own
> `ubuntu:24.04` image (`docker/webrtc/Dockerfile` + `backends/webrtc/`). The
> authoritative reference is now **`docs/webrtc.md`**. The Selkies notes below are
> kept only for context.
The "smooth *and* stays in the browser" backend the roadmap wanted. Adopted
**Selkies-GStreamer** (`selkies-project/selkies`, pinned `v1.6.2`) rather than
building a WebRTC stack from scratch. How it slots in:
- **Same capture model as Sunshine**: `PROGRAMS="xorg openbox selkies"` reuses the
  shared Xorg-dummy + openbox + launcher (game GPU via VirtualGL). Selkies captures
  that X display, GPU-encodes it (**VA-API `vah264enc`**) and streams WebRTC.
- **Input is the key difference from Sunshine — NOT uinput.** Selkies injects
  mouse/keyboard via **XTEST straight into the container's own X server** (exactly
  like TigerVNC/x11vnc), so it never touches the global `/dev/uinput`, never leaks
  to the host pointer, and **multiboxes like the VNC backends**. The *only* Selkies
  piece that uses uinput is the gamepad joystick interposer — **intentionally NOT
  installed** (Dofus is mouse/keyboard). So `webrtc` is safe on a desktop host;
  setup.sh needs no special-casing (it already gives every backend `/dev/dri` +
  video/render groups and gates all uinput/host-net logic on `sunshine`).
- **No gateway, no nginx.** Selkies serves its own HTML5 app (`/opt/gst-web`) +
  WebSocket signaling on one port; `backends/selkies/start.sh` runs it directly on
  `VNC_PORT` with Selkies' built-in basic auth (`dofus` / `VNC_PASSWORD`).
- **Audio** rides the same WebRTC transport: Selkies records the *default* sink's
  monitor, and `start-pulse.sh` already makes `dofus_null` the default sink (the
  game is pinned there), so it captures game audio with no extra config.
- **GStreamer = Debian system packages, NOT the upstream tarball (resolved the
  hard way, 2026-06-27).** Upstream ships GStreamer GPL tarballs only for **Ubuntu**,
  and their bundled GStreamer *Python* bindings (`_gi_gst`) are compiled for Ubuntu's
  Python — 3.10 on 22.04, 3.12 on 24.04. `debian:12` is **Python 3.11**, so the
  bundled `_gi_gst.cpython-310*.so` can't be imported (`cannot import name
  '_gi_gst'`); no Ubuntu tarball matches 3.11. Fix = use **Debian's own GStreamer
  1.22** (`python3-gst-1.0` + `gstreamer1.0-plugins-{base,good,bad,ugly,libav}`
  + `-nice` for ICE + `-pulseaudio` + `gir1.2-gst-plugins-{base,bad}-1.0` for the
  `GstWebRTC` typelib). The `selkies_gstreamer` wheel is pure Python, so it runs on
  the system GStreamer. This keeps `debian:12` intact (rebasing on Ubuntu would
  break the pinned Sunshine/KasmVNC bookworm `.deb`s). `evdev` (a wheel dep) has no
  bookworm-new-enough package, so it's pip-compiled with a gcc/python3-dev/libc6-dev
  toolchain that's **purged in the same layer**.
- **Encoder** overridable via `SELKIES_ENCODER` (`vah264lpenc` for low-power-only
  GPUs, `x264enc` to force software). Default `vah264enc`.
- **WebRTC/ICE networking (make-or-break, fixed 2026-06-27):** "slow to connect +
  not smooth even on localhost" = media negotiating through the internet. Two fixes,
  both now default: (1) the webrtc override uses **`network_mode: host`** so the
  container offers real `127.0.0.1`/LAN **host** ICE candidates (bridged only gives
  the `172.x` bridge IP + STUN reflexive → a same-host browser routes over the
  internet); safe because Selkies never touches `/dev/input`/uinput. (2) `start.sh`
  **clears STUN/TURN** (Selkies defaults STUN→Google, TURN→public `openrelay` relay,
  which is actively harmful same-host) — re-enable via `SELKIES_STUN_HOST`/
  `SELKIES_TURN_*` for remote/NAT. Also: **use Chrome, not Firefox** (Firefox H.264
  WebRTC decode is weak → stutter). Verify with `typ host` candidates in selkies.log.
- **Verified on HW (2026-06-27):** the container builds, Selkies runs and listens on
  `:8080` (basic auth `dofus`/`VNC_PASSWORD` → 401/200), and `vainfo` confirms
  `VAProfileH264High: VAEntrypointEncSlice` on the RX 6950 XT with the pipeline
  touching `amdgpu`. **Still to confirm by actually playing:** end-to-end browser
  video/input into the game and latency vs. TigerVNC.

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
  groups — `setup.sh` detects those GIDs and writes them to `group_add` in the
  gitignored `docker-compose.override.yml` (per host). The committed
  `docker-compose.yml` only adds the portable `SYS_ADMIN`/`SYS_RAWIO` caps; all
  host-specific GIDs/devices/ports live in the override.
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
- **Multi-instance Sunshine input isolation (FUTURE GOAL)** — run several Sunshine
  instances with isolated mouse/keyboard. Blocked because the Linux **input
  subsystem isn't namespaced**: every device created via the global `/dev/uinput`
  is visible host-wide, and inputtino stamps all instances' devices with identical
  names/product-ids and **no per-instance `UNIQ`** (LizardByte#793), so they can't
  be told apart. Path: build a **UNIQ-patched Sunshine/inputtino** (set `UNIQ` from
  an env var) + a per-container device-routing shim (selective `mknod` + fake-udev
  à la games-on-whales/Wolf) so each container's Xorg attaches only its own
  devices. Until then: **multibox on TigerVNC** (XTEST into each Xvnc = no
  cross-talk); Sunshine stays single-instance. Note `1× Sunshine + N× VNC` is fine
  — VNC never touches uinput/`/dev/input`. See `docs/multi-instance-sunshine.md`.

## Working in this repo

- First-time / backend change: `./setup.sh` (writes `.env` + override), or edit
  `.env` directly. Build/run: `docker compose up -d --build`; after big Dockerfile
  changes use `--no-cache`. Web UI at `http://localhost:8080` (browser backends).
- Inspect services: `docker exec dofus supervisorctl status`.
- This is a solo project; commits go straight to `main`. End commit messages with
  the `Co-Authored-By` trailer.
