# ARM64 support — Radxa Orion O6/O6N (FEX-emu, GPU-accelerated)

**Status (2026-06-30): Phases 0/1/2/4 DONE — the ARM image builds, runs on the O6N,
and the x86_64 launcher+game run under FEX (software-rendered, browser via tigervnc).
Phase 3 (GPU game render) spiked: Mali is reachable in-container, but the GPU *display*
is blocked on a GBM compositor that needs GStreamer 1.24 (not on Debian 12) — see
below.** Decision: **Radxa Orion O6/O6N first; FEX-emu (primary), box64 fallback.**

**Testable right now:** `http://<board>:8080` (user `dofus`) → the Ankama Launcher
running under FEX. The game runs too, but **software-rendered** (llvmpipe) until Phase 3
lands the GPU display.

Implemented in the repo:
- **`Dockerfile.arm64`** — debian:12 arm64 image: CIX Mali userspace + FEX-from-
  source (thunks) + x86 rootfs + AppImage + the `core/` streaming stack + tigervnc.
- **`core/launcher/ankama-launcher.sh`** — arch-gated `EMU_PREFIX` (FEX on aarch64,
  VirtualGL on x86), pins the FEX rootfs/thunk env on the `fex` path.
- **`setup.sh`** — `uname -m` branch: picks `Dockerfile.arm64` + `linux/arm64` +
  `EMULATOR=fex`, passes `/dev/mali0` + `video`/`render` groups, skips x86 GPU detect.
- **`docker-compose.yml`** — `DOCKERFILE`/`PLATFORM` build knobs + `EMULATOR` env.
- **CI** — an `arm64-validate` leg (`docker buildx --check` + shell syntax; a full
  emulated FEX build / play-test needs the board).

---

## Why this is hard, and what is feasible

Everything in the stack is **x86_64-only on Linux**: the Ankama Launcher (Electron
AppImage) and Dofus Unity (`UnityPlayer.so` + `Dofus.x64`). Ankama ships no ARM Linux
build. So on ARM64 the launcher + game must be **CPU-emulated**; the GPU is reached
separately by forwarding GL/Vulkan to the **native ARM driver** (emulation covers CPU
instructions, not the GPU).

Dofus on Linux creates an **OpenGL 4.6 Core** context (verified — see `CLAUDE.md`).
That decides per-device GPU feasibility:

| Device | GPU / stack | Max desktop GL | Verdict |
|---|---|---|---|
| **Radxa Orion O6 / O6N** (CIX P1, Mali Immortalis-G720) | ARM proprietary Mali (`mali_kbase` + Vulkan 1.4 `r54p1`) + **Zink** | **4.6** (Zink-on-Vulkan) | ✅ **Proven feasible & GPU-accelerated** (see Phase 0). |
| Raspberry Pi 5 (VideoCore VII / V3D) | V3D + V3DV | **3.1** core | ⚠️ Out of scope. V3D can't give a desktop GL 4.x core context → likely broken/unplayable. |

---

## Verified GPU stack on the O6N (board facts)

- OS: **Debian 12 bookworm aarch64**, kernel `6.6.89-3-sky1` (Radxa Sky1), 12 cores /
  46 GB RAM. GNOME-Wayland session. Docker 29.6.1 (rootless).
- GPU: **Mali-G720-Immortalis**, ARM **proprietary** driver — kernel `mali_kbase`,
  userspace Vulkan **1.4.305** `r54p1` (`libmali.so`). **NOT** panthor/PanVK.
- **GPU device node = `/dev/mali0`** (char 10,114, world-rw). The `/dev/dri/renderD12x`
  nodes are **display controllers** (CIXH5010 / `linlondp`), *not* the GPU — so the
  container passes through **`/dev/mali0`**, not a DRI render node.
- Desktop OpenGL = **Zink** (GL-on-Vulkan) from CIX's `cix-mesa` (`cixgpu-compat`,
  Mesa 25.1.5). Vulkan ICD: `/etc/vulkan/icd.d/mali.json` → `libmali.so`.
- **Mali userspace is apt-installable** (no blob-hunting) from the board's repos:
  - `https://archive.cixtech.com/debian bookworm main`
  - `https://radxa-repo.github.io/cd8180-bookworm cd8180-bookworm main`
  - Packages: `cix-gpu-umd` (libmali/Vulkan), `cix-mesa` (Zink), `cix-libglvnd`,
    `cix-libdrm` — or the `task-cix-gpu` metapackage.
- User needs groups **`video`(44)** + **`render`(105)** for GPU access.

---

## Phase 0 — validation spike (DONE, reproducible recipe)

Run on the board, outside Docker. Proves (a) FEX runs the x86_64 binaries and (b) an
emulated x86_64 GL/Vulkan app reaches the Mali GPU via FEX thunks.

### 1. Build FEX from source **with thunks** (Debian 12, clang-14 works)

```bash
# Build deps (beyond the FEX wiki list, these were also required on Debian 12):
sudo apt-get install -y git cmake ninja-build pkgconf clang llvm lld binfmt-support \
  libssl-dev python3-setuptools nasm python3-clang squashfs-tools squashfuse \
  g++-x86-64-linux-gnu libgcc-12-dev-amd64-cross libstdc++-12-dev-amd64-cross \
  libgcc-12-dev-i386-cross libstdc++-12-dev-i386-cross \
  llvm-dev libclang-cpp-dev libclang-14-dev \
  libclang-dev libxcb-present-dev libxcb-dri2-0-dev libxcb-dri3-dev libxcb-glx0-dev \
  libxcb-shm0-dev libxshmfence-dev libvulkan-dev libx11-dev libxext-dev libxfixes-dev \
  libxrender-dev libxcb1-dev libxrandr-dev libxi-dev libasound2-dev libwayland-dev \
  libxkbcommon-dev libx11-xcb-dev libglvnd-dev
# mesa GL/EGL dev + libdrm-dev MUST match the installed backports mesa (else conflicts):
sudo apt-get install -y -t bookworm-backports mesa-common-dev libgl-dev libglx-dev \
  libopengl-dev libegl-dev libgles-dev
sudo apt-get install -y libdrm-dev=2.4.123-1~bpo12+1 libdrm2=2.4.123-1~bpo12+1 \
  libdrm-radeon1=2.4.123-1~bpo12+1 libdrm-nouveau2=2.4.123-1~bpo12+1 \
  libdrm-freedreno1=2.4.123-1~bpo12+1 libdrm-tegra0=2.4.123-1~bpo12+1 \
  libdrm-etnaviv1=2.4.123-1~bpo12+1 libdrm-amdgpu1=2.4.123-1~bpo12+1 \
  libdrm-common=2.4.123-1~bpo12+1

git clone --recurse-submodules --shallow-submodules https://github.com/FEX-Emu/FEX.git
cd FEX && mkdir Build && cd Build
CC=clang CXX=clang++ cmake -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_BUILD_TYPE=Release \
  -DUSE_LINKER=lld -DENABLE_LTO=True -DBUILD_TESTING=False -DENABLE_ASSERTIONS=False \
  -DBUILD_THUNKS=True -DBUILD_FEXCONFIG=False \
  -DLLVM_DIR=/usr/lib/llvm-14/lib/cmake/llvm -G Ninja ..
ninja && sudo ninja install && sudo ninja binfmt_misc
```
Installs: `FEXInterpreter`/`FEXBash`/`FEXServer`, guest thunks in
`/usr/share/fex-emu/GuestThunks`, host thunks in
`/usr/lib/aarch64-linux-gnu/fex-emu/HostThunks`, overlay map `/usr/share/fex-emu/ThunksDB.json`
(GL, Vulkan, drm, asound, wayland — note: no EGL entry).

### 2. Fetch the x86 rootfs (headless → force TTY UI; zenity fails with no display)

```bash
FEXRootFSFetcher -y -x --force-ui=tty --distro-name=ubuntu --distro-version=24.04 --distro-list-first
# Extracts to ~/.fex-emu/RootFS/Ubuntu_24_04/ (+ .sqsh). The config path is flaky, so
# pin the rootfs explicitly on every run:
export FEX_ROOTFS=$HOME/.fex-emu/RootFS/Ubuntu_24_04
export FEX_THUNKHOSTLIBS=/usr/lib/aarch64-linux-gnu/fex-emu/HostThunks
export FEX_THUNKGUESTLIBS=/usr/share/fex-emu/GuestThunks
```

### 3. Enable a thunk per app and test the GPU

Thunks are **opt-in per executable** via `~/.fex-emu/AppConfig/<exe>.json`:
```bash
mkdir -p ~/.fex-emu/AppConfig
echo '{ "ThunksDB": { "Vulkan": 1, "GL": 1 } }' > ~/.fex-emu/AppConfig/vulkaninfo.json
FEXBash -c "vulkaninfo --summary | grep -iE 'deviceName|driverInfo|apiVersion'"
```

### Phase 0 RESULTS (verified 2026-06-29)

- `FEXBash -c 'uname -m'` → **x86_64** ✅ (FEX runs x86_64 on the CIX P1).
- x86_64 `vulkaninfo` **without** thunk → `llvmpipe` (software).
- x86_64 `vulkaninfo` **with** Vulkan thunk → **`Mali-G720-Immortalis`, apiVersion
  1.4.305, driver r54p1** ✅ — identical to the host. **Emulated x86_64 reaches the
  real Mali GPU.**

---

## Phase 1a — GPU plumbing PROVEN inside a container (2026-06-30)

Built a minimal `debian:12-slim` arm64 image on the O6N with just the CIX Mali
userspace + `vulkan-tools`, ran it with `--device /dev/mali0`:

```
deviceName = Mali-G720-Immortalis
driverName = Mali-G720-Immortalis
apiVersion = 1.3.296   driverInfo = v1.r53p0-...
```

**The container reaches the real Mali GPU** (no llvmpipe) — so `/dev/mali0` + the
apt-installed userspace is the whole story; no host blob bind-mounts needed.
Specifics learned (all folded into `Dockerfile.arm64`):

- **Repos:** the public CIX archive's HTTPS cert is **untrusted inside a slim
  container** (private CA → `Could not handshake`), so apt falls back to the
  **Radxa repos** (`radxa-repo.github.io/{bookworm,cd8180-bookworm}`), which carry
  the same `cix-*` packages. Use `[trusted=yes]` (skips GPG; the Radxa key isn't in
  the image). The Radxa userspace is slightly older (**r53p0 / Vulkan 1.3** vs the
  host's r54p1 / 1.4) but **works fine against the kernel `mali_kbase`** — exact
  version-matching to the host is NOT required.
- **Missing runtime deps:** `libmali.so` links `libdrm.so.2` + `libwayland-server.so.0`
  which the `cix-*` packages do **not** pull — without `libdrm2` + `libwayland-server0`
  the ICD fails to load and the loader reports "no drivers." (A leftover
  `libxcb-dri3.so.0` warning from a secondary ICD scan is benign.)
- **Build quirk:** rootless BuildKit on the board has no DNS in the default build
  network → build with **`docker build --network=host`**.
- **GPU node:** `/dev/mali0` is `crw-rw-rw-` (world-rw), so rootless `--device`
  passthrough needs no extra perms; `video`/`render` groups are belt-and-suspenders.

The full chain (x86_64 `vulkaninfo` **under FEX** in the container → Mali) composes
Phase 0 (FEX→Mali on the host) with this (Mali in a container) — the in-image FEX
build is the only remaining unproven layer, and it's a direct port of the proven
Phase-0 host recipe.

## Consequence for the game's display path (GL, not Vulkan)

Dofus uses **OpenGL**, which on this board only hits the GPU via **Zink → Vulkan**, and
Zink needs a **GPU-backed display surface**. A software **Xvnc + GLX would fall back to
llvmpipe**. So the default TigerVNC/Xvnc path will **not** GPU-accelerate the game on
ARM. The game must run on a **GPU-backed compositor** — reuse the **webrtc backend's
Xwayland-rootful + gst-wayland-display** approach (`docs/webrtc.md`), where the Mali GPU
provides the GL surface (and can also encode the stream). This is **required** on ARM,
not optional.

---

## Already wired in the repo (hardware-independent, arch-gated)

The emulator selection is in place; the x86_64 VirtualGL path is unchanged:
- `core/launcher/ankama-launcher.sh` — on `aarch64`, prepends `FEXInterpreter`
  (`EMULATOR=fex`, default) or `box64` (`EMULATOR=box64`) via `EMU_PREFIX`. On x86_64 it
  still uses `vglrun -d egl0`.
- `EMULATOR` plumbed through `entrypoint.sh`, `core/supervisor/launcher.conf`, `.env.example`.

---

## Remaining phases

### Phase 1 — `Dockerfile.arm64` — ✅ DONE (2026-06-30, built + run on the O6N)
`debian:12` (bookworm) arm64, reuses all `core/` scripts. Installs CIX/Radxa Mali
userspace (`cix-gpu-umd cix-mesa cix-libglvnd cix-libdrm` + `libdrm2 libwayland-server0`)
+ FEX-2605 from source (`-DBUILD_THUNKS`) + Ubuntu-24.04 x86 rootfs (extracted to
`/opt/fex-rootfs`) + per-app thunk AppConfig + the streaming stack + tigervnc.
- **1a (GPU-plumbing proof):** ✅ container with `--device /dev/mali0` → `vulkaninfo` =
  **Mali-G720-Immortalis**, no llvmpipe — proven both in a minimal image and in the full
  running container.
- **1b (launcher under FEX):** ✅ the x86_64 Electron launcher runs under FEXInterpreter
  on the board (`FEXServer`+`zaap` alive; full bootstrap in the log; web UI HTTP 200).
- Gotchas folded in: FEX extracts the rootfs to `/root/.local/share/fex-emu/RootFS/...`
  (XDG, not `~/.fex-emu`) — locate it by `find` with a hard empty-guard; rootless
  BuildKit needs `--network=host`; the shared `entrypoint.sh` no longer hardcodes
  KasmVNC's `setpasswd` (uses the selected backend's, non-fatal).

### Phase 3 — GPU-backed display (and the ARM webrtc path)
Wire the **Xwayland-rootful + gst-wayland-display** compositor (the `backends/webrtc/`
approach) so the game's `GL → Zink → Mali` works, then in-game play-test + FPS. (A
software Xvnc backend runs but only on llvmpipe — proven: the tigervnc arm64 image
reaches Mali via Vulkan but its *display* is llvmpipe, so the game would be CPU-rendered.)

**Phase 3 display-stack facts (probed on the O6N host, 2026-06-30):**
- Every `/dev/dri` node — `card0–4` AND `renderD128–132` — is the **`linlondp`**
  display-controller driver, **not** the GPU. The GPU is only `/dev/mali0`. So a
  compositor that expects a DRM **render node** for the GPU (wlroots/Smithay GBM) finds
  only display controllers — the standard headless-GPU recipe doesn't map cleanly.
- **The GPU EGL path is the `GBM` platform:** `eglinfo` GBM section reports
  `EGL vendor: ARM`, `1.5 Valhall-"r54p1"` = the proprietary Mali driver. ✅
- **`surfaceless` EGL → `Mesa Project`** (Zink/llvmpipe), i.e. NOT the GPU. ✗
- Consequence: the headless compositor must render GL through the **GBM/Mali EGL**,
  not surfaceless. `weston` is apt-installable (bookworm 10.0.1); `gnome-shell` +
  `Xwayland` are on the host (and **`Xwayland` is in `cixgpu-compat`'s "cix" proprietary
  list** — promising for an Xwayland-rootful game display).

**Phase 3 spike results (in-container, on `dofus-arm64` + weston/Xwayland, 2026-06-30):**
- ✅ **Headless GBM reaches Mali INSIDE the container:** `eglinfo` GBM section →
  `EGL vendor: ARM, Valhall r53p0` with just `--device /dev/mali0 --device /dev/dri`.
  The ARM GBM path uses `/dev/mali0` (world-rw), so no DRM-master fight with the host.
- **GPU driver selection = libglvnd EGL vendor.** Two vendors ship: Mesa
  (`libEGL_mesa.so`, software/Zink) and **cix** (`libEGL_cix.so`, ARM Mali) via
  `/opt/cixgpu-compat/share/glvnd/egl_vendor.d/40_cix.json`. `cixgpu-compat` picks per
  executable from `app.json`; force it for any app with
  `__EGL_VENDOR_LIBRARY_FILENAMES=/opt/cixgpu-compat/share/glvnd/egl_vendor.d/40_cix.json`.
- ✗ **weston is a dead end here.** Its headless backend defaults to the Mesa *software*
  EGL device (it can't open the `linlondp` `/dev/dri` render nodes — `render`-group
  perms — and falls back to `EGL_MESA_device_software` = llvmpipe). Forcing the cix
  vendor makes weston **segfault** — the proprietary Mali EGL doesn't support weston's
  surfaceless/pbuffer headless path; it wants a real **GBM device**.
- ⇒ A GBM-device-based headless compositor is required. Candidates tried/assessed:
  - **`mutter --headless`** — ✗ creates no Wayland socket without logind/seat (its
    native backend wants DRM master); not viable headless in a rootless container.
  - **`gst-wayland-display`** (games-on-whales Smithay — the webrtc backend's
    compositor, the *right* tool: explicit GBM device + DMABuf, no DRM master) — ✗ on
    Debian 12 because it **requires GStreamer 1.24** (`gstreamer-allocators` `v1_24`
    feature; Rust edition 2024 / ≥1.88). Debian 12 ships GStreamer **1.22** (and CIX's
    `cix-gstreamer` is 1.22.1). This is exactly why the x86 webrtc image is Ubuntu-24.04.
### Phase 3 — built the Ubuntu/GBM compositor; hit a proprietary-driver WALL (2026-06-30)
Rebased the GPU image on **Ubuntu 24.04** and got the hard parts working on arm64:
- ✅ **CIX Mali userspace installs & runs on Ubuntu noble** (`vulkaninfo` → Mali-G720).
  Gotcha: the bookworm CIX/Radxa repos also carry a patched ffmpeg (`+cix`) that breaks
  noble GStreamer — so **remove the CIX repos right after installing the Mali debs**
  (the libs live in `/opt`, they persist).
- ✅ **GStreamer 1.24 + libwayland 1.23 + Rust + `gst-wayland-display` all build on
  arm64** (`waylanddisplaysrc` plugin loads). (`gst-wayland-display` needs GStreamer
  1.24 — the reason for the Ubuntu base.)
- ✅ render-node access solved with a **udev rule** `SUBSYSTEM=="drm", KERNEL=="renderD*",
  MODE="0666"` (rootless Docker can't map the host `render` gid; the nodes are `0660`).

**THE WALL — the Smithay/GBM headless-compositor model is incompatible with this GPU:**
- The Mali GPU has **no DRM render node** — every `/dev/dri` node is the `linlondp`
  *display controller*. The GPU is reachable only via `/dev/mali0`.
- The **only** EGL that renders on Mali is the **proprietary `libEGL_cix`** (GBM platform
  → `vendor ARM`), and it exposes **NO DMABuf extensions**
  (`EGL_EXT_image_dma_buf_import*` absent). `gst-wayland-display`'s Smithay compositor
  **requires DMABuf** → it gets "Supported DMA formats: []" and **SIGSEGVs**.
- The **Mesa/Zink** EGL (which *does* support DMABuf and can render on Mali via the Mali
  Vulkan ICD) **can't initialize on GBM** here — Mesa needs a GPU DRM render node to bind
  GBM, and there is none (the linlondp nodes have no Mesa render driver). EGL GBM with
  Mesa/Zink returns nothing.
- weston/mutter headless are also out: weston's surfaceless EGL **SIGSEGVs** under the
  proprietary driver; mutter `--headless` needs logind/DRM-master (no Wayland socket in a
  rootless container).
- Net: Mali rendering on this board only happens through the **proprietary EGL on the
  desktop KMS path** (mutter/Xorg holding DRM master on a `linlondp` head) — which the
  proprietary stack supports but does NOT expose as the headless/offscreen/DMABuf
  primitives every Linux game-streaming compositor is built on.

**UPDATE — the CIX SDK (`r54p1` libmali) IS the missing driver piece, but not sufficient
alone (2026-06-30, deeper dig):**
- The earlier "no DMABuf" conclusion was an artifact of the **Radxa mirror's older
  `r53p0`** libmali. The **CIX archive's `r54p1`** (`2.0.0-cixdeb12-260603`, what the host
  runs) **does advertise `EGL_EXT_image_dma_buf_import` + `_modifiers` on GBM**. Installed
  it in-container by bypassing the cixtech TLS cert
  (`Acquire::https::archive.cixtech.com::Verify-Peer "false"` + `[trusted=yes]`).
- With `r54p1`, the cix EGL initializes on Mali under Smithay (gets past the SIGSEGV).
- **But `gst-wayland-display` still doesn't run on this GPU without source patches**, because
  it assumes a Mesa-style GPU:
  1. Its renderer uses `EGLDevice::enumerate()` (the EGL *device* platform), which on this
     board only exposes **Mesa** devices — the proprietary Mali EGL is **GBM-platform-only**
     and never registers as an EGL device. → Patched `setup_renderer` to build the
     `EGLDisplay` from a **GbmDevice** instead (compiles, routes to Mali).
  2. `new_gbm_device()` resolves the node via `DrmNode::dev_path()` → **udev**, which isn't
     populated in the container. → Patched with a udev-free `/dev/dri` scan fallback.
  3. **Still failing:** `new_gbm_device` returns `None` (gbm_create_device on the
     `renderD128` *render* node), and the dmabuf format list stays empty. Likely the
     `linlondp` **render** nodes don't support GBM allocation (only the **card**/KMS nodes
     do — which is how the host desktop uses Mali, needing DRM-master). Next would be
     pointing the compositor at a KMS card node (DRM-master/seat handling) or further
     Smithay patches. **This is a real multi-step compositor port, not a drop-in.**
- **Bottom line for "is the SDK enough?": necessary, not sufficient.** The SDK unblocks the
  driver/DMABuf layer; a working GPU display still needs gst-wayland-display (or another
  compositor) ported to the GBM-only / KMS-card Mali model + container udev/DRM-master.

**Realistic options (none easy):**
1. **Accept software (llvmpipe) for now** — the shipped tigervnc image already plays the
   game CPU-rendered. Viable stopgap; Dofus is not GPU-heavy.
2. **Xorg + cix GL on a spare `linlondp` KMS head** (the board has `card0–4`): give the
   container a free card + DRM master, run real Xorg with the cix GL driver (no Wayland,
   no DMABuf, no Smithay), game renders on Mali via GLX, capture with x11vnc → gateway.
   Most promising GPU path, but needs DRM-master/seat handling in a rootless container.
3. **Wait for open-source Mali** — if CIX/Radxa ship **panthor + PanVK** (Mesa), the GPU
   gains a real DRM render node + DMABuf, and the gst-wayland-display path "just works"
   (that was the original Phase-0 assumption before we found it's the proprietary blob).
- **rootless-Docker device note:** pass `--device /dev/mali0` (world-rw) + the `/dev/dri`
  nodes (need the udev `0666` rule); the host user is in `render`(105)/`video`(44).

**The ARM webrtc image must be Debian-12-based, NOT Ubuntu-24.04** like the x86 webrtc
image. Rationale (resolves the blockers that made webrtc "x86-only"):
- **Base clash → Debian.** The CIX Mali userspace (`cix-*` debs, libmali, Zink) is built
  for bookworm; a Debian-12 base keeps it compatible. (Cost: Debian ships GStreamer
  **1.22**, not 1.24 — but `gst-wayland-display`/`webrtcsink` build against ≥1.22, and
  `gst-plugins-rs` 0.14 only needs ≥1.22. Rust edition-2024 comes from `rustup`, fine on
  arm64.)
- **Login browser → `chromium` (arm64).** On Debian `chromium` is a real arm64 `.deb`
  (NOT Ubuntu's snap stub) — **already proven**: `Dockerfile.arm64` installs
  `chromium`+`chromium-sandbox` and the launcher's login browser works. So drop the
  `google-chrome` amd64 install the x86 webrtc image uses.
- **Video encode → `cix-gstreamer`.** The board has no Mesa VA-API (`vah264enc` won't
  exist); it encodes through a separate **VPU**. CIX ships **`cix-gstreamer` 1.22.1**
  (VPU-aware) — the candidate encoder source for `webrtcsink` (vs the x86 `vah264enc`).
  Exact element TBD on hardware.
- **FEX in the image too.** The game runs emulated, so this image also bakes FEX +
  thunks + the x86 rootfs (same recipe as `Dockerfile.arm64`).

### Phase 4 — setup / compose / CI multi-arch
`setup.sh` `uname -m` branch: pick `Dockerfile.arm64`, set `EMULATOR=fex`, skip the
x86 AMD/NVIDIA/VirtualGL host detection, but **pass `/dev/mali0`** + groups
`video`/`render` in `docker-compose.override.yml`. Parameterize `docker-compose.yml`
`dockerfile:`/`platform:`. Add an arm64 CI build leg (build-only; play-test needs HW).

---

## Container device/passthrough cheat-sheet

- Device: **`/dev/mali0`** (the GPU). Optionally `/dev/dri` for KMS/display if the
  compositor needs it.
- Groups: `video`, `render` (host GIDs 44 / 105 on this board).
- Vulkan ICD inside the image: `cix-gpu-umd` provides `/etc/vulkan/icd.d/mali.json`.
- FEX thunks: guest `/usr/share/fex-emu/GuestThunks`, host
  `/usr/lib/aarch64-linux-gnu/fex-emu/HostThunks`; enable per-app via
  `AppConfig/<exe>.json` `{"ThunksDB":{"GL":1,"Vulkan":1}}`.

---

## Verification checklist

- **Phase 0 (done):** x86_64 `vulkaninfo` under FEX → Mali-G720 (not llvmpipe). ✅
- **Phase 1a:** same, but inside the arm64 container (`--device /dev/mali0`).
- **Phase 1b:** Ankama launcher (Electron) window opens under FEX.
- **Phase 3:** Dofus game log shows Mali `Renderer:` + `OpenGL 4.6` (via Zink), and the
  game is interactive on the GPU-backed compositor; measure FPS vs llvmpipe.
- **No x86 regression:** an amd64 `docker build` + TigerVNC launch still uses `vglrun`
  (the `EMULATOR` change is arch-gated, default unchanged on x86_64).
