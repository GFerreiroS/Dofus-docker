# ARM64 support — Radxa Orion O6/O6N (FEX-emu)

**Status (2026-07-01): WORKING on software rendering.** The x86_64 Ankama Launcher +
Dofus run on the aarch64 CIX P1 (Mali-G720) board, emulated with **FEX-emu**, streamed
to a browser via TigerVNC. **GPU acceleration is NOT available** — the proprietary Mali
driver can't be used by a headless container compositor (full analysis below). Software
rendering was optimized **~245×** and is now usable (Dofus is turn-based; combat is fine
at 1080p, ~5–10 FPS).

**Run it:** `setup.sh` on an aarch64 host picks `Dockerfile.arm64`; or directly:
```
docker run -d --name dofus-arm64 --restart unless-stopped \
  --device /dev/mali0 --device /dev/dri --group-add 44 --group-add 105 \
  -p 8080:8080 -p 5000:5000 -p 3000:3000 --shm-size=2gb \
  -v dofus_home:/home/dofus \
  -e VNC_PASSWORD=dofus123 -e VNC_BACKEND=tigervnc -e EMULATOR=fex \
  dofus-arm64
```
Then open `http://<board>:8080` (user `dofus`), log into Ankama, launch Dofus.

---

## 1. What works, and the architecture

Everything in the stack is **x86_64-only on Linux** (the Electron launcher and
`Dofus.x64`/Unity); Ankama ships no ARM Linux build. So on ARM the launcher + game are
**CPU-emulated by FEX-emu**, and `core/` (X11/VNC/audio/web/monitor — pure Python/shell)
runs natively on aarch64.

- **`Dockerfile.arm64`** (debian:12 arm64): CIX Mali userspace + **FEX-2605 built from
  source with thunks** + an Ubuntu-24.04 x86 rootfs (baked to `/opt/fex-rootfs`) +
  per-app thunk `AppConfig` + the extracted Ankama AppImage + the `core/` stack +
  TigerVNC. Debian chosen so the bookworm CIX Mali debs and Debian's real `chromium`
  arm64 (for OAuth login — not Ubuntu's snap stub) both work.
- **`core/launcher/ankama-launcher.sh`** — arch-gated: on aarch64 prepends
  `FEXInterpreter` (`EMULATOR=fex`, default) or `box64`; on x86_64 keeps `vglrun`. Also
  pins the FEX rootfs/thunk env **and the software-GL env** (see §2).
- **`setup.sh`** `uname -m` branch → `Dockerfile.arm64` + `linux/arm64` + `EMULATOR=fex`,
  passes `/dev/mali0` + `video`/`render` groups, skips x86 GPU detection.
- **`docker-compose.yml`** — `DOCKERFILE`/`PLATFORM`/`EMULATOR` knobs (x86 path unchanged).
- **CI** — `arm64-validate` leg (`docker buildx --check` + `bash -n`; a real build needs
  the board + a multi-hour emulated FEX compile).

The GL thunk **does** engage for the real game: the Dofus log shows
`Renderer: llvmpipe (LLVM 15.0.6, 128 bits)` — that's the **native aarch64** llvmpipe
(LLVM 15 = the debian host; the x86 rootfs Mesa is LLVM 20), reached via the FEX GL thunk
+ `AppConfig/Dofus.x64.json` `{"ThunksDB":{"GL":1}}`. So rendering is native software, not
double-emulated.

---

## 2. The performance fix — software GL, ~245× (the single biggest win)

**Symptom:** the game was ~2.4 FPS (glxgears on the game path) — effectively frozen.

**Root cause:** the CIX Mali userspace puts its proprietary `libGL`/`libglvnd` ahead of
Mesa (`/etc/ld.so.conf.d/00-cixgpu-pro.conf`, `01-cixgpu-compat.conf`). So `libGL`
resolved to the Mali driver, which — with no usable GPU path headless — fell back to
Mesa's **`softpipe`** (the *slow reference* rasterizer) or failed GLX outright
(`couldn't find RGB GLX visual or fbconfig`).

**Fix (in `ankama-launcher.sh`, aarch64 branch):** force standard Mesa **`llvmpipe`**:
```sh
export LD_LIBRARY_PATH=/usr/lib/aarch64-linux-gnu      # std Mesa before the cix /opt libs
export __GLX_VENDOR_LIBRARY_NAME=mesa                  # glvnd: Mesa vendor, not cix
export GALLIUM_DRIVER=llvmpipe                         # fast rasterizer, not softpipe
```
Measured on the exact game path (x86_64 under FEX, on the real Xvnc `:0`): **2.4 → ~590
FPS** glxgears. Xvnc's GLX is fine once Mesa is used — **no need to change the X server**.

### Runtime profile (why ~5–10 FPS in the real game, and why 1080p is fine to keep)
Live `top -H` while Dofus renders:
- **Main thread pegged at ~100% of one core** — the FEX-emulated Unity main loop + GL
  command submission (through the thunk). This is the bottleneck.
- 12 `llvmpipe-*` worker threads, several only 17–70% busy — **waiting on the main
  thread**, i.e. *not* fill-rate-bound.
- System at **0% idle** (all 12 cores used).

So the game is **CPU/main-thread-bound, not resolution-bound** → lowering resolution
barely helps, so **keep 1080p** (Dofus UI is poor at lower res). The CPU has
`atomics`/`lrcpc`/`ilrcpc`, so FEX already uses cheap hardware TSO emulation — FEX tuning
won't move the needle. The real remaining lever is **in-game graphics settings**
(quality/shadows/effects/view-distance), which cut draw-call submission *and*
rasterization while keeping the 1080p UI. ~5–10 FPS at 1080p software is near the ceiling
for this approach; Dofus combat is turn-based so it's playable.

---

## 3. GPU acceleration — investigated deeply, BLOCKED by the proprietary driver

This section is the full record so nobody re-treads it. **Conclusion: the GPU cannot be
used by a headless container compositor on this board.** It's not an "ARM" or "Mali"
limitation in general — it's specific to CIX's **proprietary Mali blob**.

### Board GPU facts
- GPU: **Mali-G720-Immortalis**, ARM **proprietary** driver — kernel `mali_kbase`,
  userspace `libmali.so` (Vulkan 1.4 `r54p1`). **NOT** open Panfrost/PanVK.
- GPU device node = **`/dev/mali0`** (world-rw). Every `/dev/dri` node (`card0–4`,
  `renderD128–132`) is the **`linlondp` display controller**, *not* the GPU — there is
  **no GPU DRM render node**.
- Userspace is apt-installable: `cix-gpu-umd` (libmali + Vulkan ICD
  `/etc/vulkan/icd.d/mali.json`), `cix-mesa` (Zink), `cix-libglvnd`, `cix-libdrm`. From
  the CIX archive (`archive.cixtech.com/debian bookworm`) or the Radxa mirrors. The CIX
  archive's TLS cert is untrusted in a slim container → either use the Radxa mirror or
  `Acquire::https::archive.cixtech.com::Verify-Peer "false"`. `libmali.so` also needs
  `libdrm2` + `libwayland-server0` (not auto-pulled).

### What DOES work
- **Vulkan reaches Mali in-container** (`vulkaninfo` → `Mali-G720-Immortalis`) with just
  `--device /dev/mali0`. This is real but only useful to Vulkan apps — **Dofus is OpenGL**.
- Emulated x86_64 Vulkan under FEX reaches Mali too (Phase 0, via the Vulkan thunk).
- The **GBM EGL platform** reaches Mali: `eglinfo` GBM section → `EGL vendor: ARM,
  Valhall r54p1`. Surfaceless/device EGL → Mesa (software) only.

### Driver-selection mechanism (libglvnd)
Two EGL vendors ship: Mesa (`libEGL_mesa.so`) and **cix** (`libEGL_cix.so`, ARM Mali) via
`/opt/cixgpu-compat/share/glvnd/egl_vendor.d/40_cix.json`. `cixgpu-compat`'s `app.json`
routes per-executable (e.g. `Xwayland`, `gnome-shell`, `firefox` → cix). Force any app
with `__EGL_VENDOR_LIBRARY_FILENAMES=…/40_cix.json`.

### The wall (everything tried)
A headless GPU display needs a **GBM-device compositor** that renders on the GPU and hands
frames to a capture path. None work here:
- **weston headless** → falls back to `EGL_MESA_device_software` (llvmpipe); forcing the
  cix vendor **SIGSEGVs** (proprietary EGL rejects weston's surfaceless/pbuffer path).
- **mutter `--headless`** → no Wayland socket without logind/DRM-master in a rootless
  container.
- **Mesa/Zink on GBM** (would give DMABuf + Mali via the Vulkan ICD) → **can't bind GBM**:
  Mesa needs a GPU render node and there is none (linlondp has no Mesa render driver).
- **`gst-wayland-display`** (games-on-whales Smithay — the *right* tool, explicit
  GBM+DMABuf, no DRM-master): builds and runs on arm64 (on an **Ubuntu 24.04** base for
  GStreamer 1.24), but doesn't work on this GPU even after patching:
  1. It discovers GPUs via `EGLDevice::enumerate()` (EGL **device** platform) — the cix
     Mali EGL is **GBM-platform-only** and never registers as a device. → Patched
     `setup_renderer` to build the `EGLDisplay` from a `GbmDevice` (compiles).
  2. `new_gbm_device()` resolves the node via `DrmNode::dev_path()` → **udev**, absent in
     the container. → Patched with a udev-free `/dev/dri` scan (compiles).
  3. **Still fails:** `gbm_create_device()` from the cix `libgbm` returns **`ENOENT`** on
     the `renderD128` *render* node — even though `eglinfo`'s GBM works. The cix GBM
     appears to only allocate on the **KMS card** path (how the desktop uses Mali),
     needing **DRM-master + seat (seatd/logind) on a free `card*` head**.

### Is the CIX SDK enough? — *necessary, not sufficient*
The CIX SDK / the proper `r54p1` libmali **does** provide the DMABuf EGL extensions
(`EGL_EXT_image_dma_buf_import[_modifiers]`) the Radxa-mirror `r53p0` lacked — that
unblocks the *driver* layer. But the SDK is the full BSP source (`repo` manifest
`cix-linux/linux_repo/cix-manifest`, needs Ubuntu-22.04/Debian-11 host, ~100 GB, and
Radxa note **"container support is problematic"**). It does not turn the GBM-only/KMS-bound
proprietary blob into a headless-render-node GPU; `libmali` stays a blob.

### What would actually be necessary for GPU (if someone pursues it)
1. ✅ Proper `r54p1` libmali (DMABuf) — solved.
2. ✅ Device access: `/dev/mali0` + `/dev/dri` via a udev rule
   `SUBSYSTEM=="drm", KERNEL=="renderD*"|"card*", MODE="0666"` (rootless Docker can't map
   the host `render`/`video` gids; the host user IS in them).
3. ◑ Compositor port (gst-wayland-display GBM-platform + udev-free patches) — ~80% done.
4. ❌ The hard part: make the cix GBM allocate on a **KMS card node** with **DRM-master +
   seatd/libseat** on a **free `card*` head** (the desktop holds one), inside a rootless
   container — i.e. drive Mali the way the desktop does, headless. This is real,
   uncertain engineering, and it's exactly what the platform is not designed to do.

### The clean alternative: a board with an *open* GPU driver
The whole wall is the proprietary blob (no render node, no headless DMABuf). Boards whose
GPU uses an **open Mesa driver** (real render node + DMABuf) make the headless-container
GPU path "just work":
- **RK3588 (Radxa Rock 5B, Orange Pi 5, …)** — Mali **G610 + open Panfrost/PanVK** +
  Zink for GL 4.x + 8 cores. **Best bet** for GPU-accelerated emulated Dofus.
- **Raspberry Pi 5** — open V3D driver (container-friendly), **but** native GL caps at
  3.1 (Dofus needs 4.5 → Zink-on-V3DV, unproven) and only 4 weaker cores for FEX.
- Caveats everywhere: still FEX-emulated x86 (CPU-bound), GL 4.5 via Zink on a mobile GPU
  is unproven, and the emulated Unity main thread remains a factor. A GPU board helps but
  isn't a magic bullet given the emulation cost.

---

## 4. Reproducible recipe — FEX from source with thunks (Debian 12, the Phase-0 spike)

```bash
# Beyond the FEX wiki deps, Debian 12 also needs:
sudo apt-get install -y git cmake ninja-build pkgconf clang llvm lld binfmt-support \
  libssl-dev python3-setuptools nasm python3-clang squashfs-tools squashfuse \
  g++-x86-64-linux-gnu libgcc-12-dev-amd64-cross libstdc++-12-dev-amd64-cross \
  libgcc-12-dev-i386-cross libstdc++-12-dev-i386-cross \
  llvm-dev libclang-cpp-dev libclang-14-dev libclang-dev libxcb-present-dev \
  libxcb-dri2-0-dev libxcb-dri3-dev libxcb-glx0-dev libxcb-shm0-dev libxshmfence-dev \
  libvulkan-dev libx11-dev libxext-dev libxfixes-dev libxrender-dev libxcb1-dev \
  libxrandr-dev libxi-dev libasound2-dev libwayland-dev libxkbcommon-dev libx11-xcb-dev \
  libglvnd-dev
sudo apt-get install -y -t bookworm-backports mesa-common-dev libgl-dev libglx-dev \
  libopengl-dev libegl-dev libgles-dev      # must match the backports mesa
git clone --recurse-submodules --shallow-submodules -b FEX-2605 \
  https://github.com/FEX-Emu/FEX.git && cd FEX && mkdir Build && cd Build
CC=clang CXX=clang++ cmake -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_BUILD_TYPE=Release \
  -DUSE_LINKER=lld -DENABLE_LTO=True -DBUILD_TESTING=False -DENABLE_ASSERTIONS=False \
  -DBUILD_THUNKS=True -DBUILD_FEXCONFIG=False \
  -DLLVM_DIR=/usr/lib/llvm-14/lib/cmake/llvm -G Ninja ..
ninja && sudo ninja install && sudo ninja binfmt_misc
# rootfs (headless: force TTY UI; zenity fails). NOTE: FEX extracts to
# ~/.local/share/fex-emu/RootFS/<distro>, NOT ~/.fex-emu — locate it explicitly.
FEXRootFSFetcher -y -x --force-ui=tty --distro-name=ubuntu --distro-version=24.04 --distro-list-first
# enable a thunk per app, e.g. test Vulkan→Mali:
mkdir -p ~/.fex-emu/AppConfig
echo '{ "ThunksDB": { "Vulkan": 1, "GL": 1 } }' > ~/.fex-emu/AppConfig/vulkaninfo.json
FEXBash -c "vulkaninfo --summary"   # → Mali-G720-Immortalis (vs llvmpipe without the thunk)
```

### Build/runtime gotchas folded into the repo
- rootless BuildKit on the board has no build-network DNS → `docker build --network=host`.
- `Dockerfile.arm64` finds the FEX rootfs by `find` (XDG path) with a hard empty-guard so
  it can never `cp -a /.` (an early bug that copied the host root incl. `/proc`).
- `entrypoint.sh` uses the **selected backend's** `setpasswd.sh` (TigerVNC's is
  openssl-based) instead of hardcoding KasmVNC's `vncpasswd` (absent on arm64).
- `ui/index.html` has a ScriptProcessorNode audio fallback for non-secure contexts
  (AudioWorklet is unavailable over `http://<lan-ip>`).

---

## 5. Container device/passthrough cheat-sheet

- Devices: `/dev/mali0` (world-rw) + `/dev/dri`. For GPU experiments add a udev rule
  making `renderD*`/`card*` `0666` (rootless can't map the `render`/`video` gids).
- Groups: `--group-add 44` (video) `--group-add 105` (render) — host GIDs on this board.
- FEX thunks: guest `/usr/share/fex-emu/GuestThunks`, host
  `/usr/lib/aarch64-linux-gnu/fex-emu/HostThunks`; per-app via
  `~/.fex-emu/AppConfig/<exe>.json` `{"ThunksDB":{"GL":1,"Vulkan":1}}`.
- Software-GL env (the perf fix): `LD_LIBRARY_PATH=/usr/lib/aarch64-linux-gnu`,
  `__GLX_VENDOR_LIBRARY_NAME=mesa`, `GALLIUM_DRIVER=llvmpipe`.

---

## 6. Phase status

| Phase | What | State |
|---|---|---|
| 0 | FEX + thunks on the board; emulated x86 `vulkaninfo` → Mali | ✅ DONE |
| 1 | `Dockerfile.arm64` builds + runs; launcher + game under FEX | ✅ DONE |
| 2 | arch-gated launcher (`EMU_PREFIX`, FEX env, software-GL env) | ✅ DONE |
| 4 | `setup.sh`/compose/CI multi-arch | ✅ DONE |
| — | Software-render perf fix (llvmpipe, ~245×) | ✅ DONE |
| 3 | GPU-backed display | ❌ BLOCKED (proprietary Mali; see §3) |

Branch: `arm64-support`. The game is playable software-rendered at 1080p; GPU needs an
open-driver board or upstream changes to the CIX Mali stack.
