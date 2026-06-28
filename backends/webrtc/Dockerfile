# GPU-native WebRTC backend image — SEPARATE from the debian:12 image used by the
# tigervnc/kasmvnc/x11vnc/sunshine backends (those are untouched).
#
# Goal: smooth 1080p60 in a browser by keeping every frame on the GPU end-to-end:
#   waylanddisplaysrc (headless Smithay compositor, render node, NO DRM master,
#     DMABuf zero-copy) → cage (Wayland client) → XWayland → Ankama Launcher +
#     Dofus → vapostproc → vah264enc (VA-API) → webrtcsink (browser + signalling
#     + data-channel input)
#
# Base: ubuntu:24.04 — needs GStreamer 1.24 + Rust 1.88 (edition 2024) for
# gst-wayland-display, neither of which bookworm has. This is THIS backend's own
# image; it shares nothing with the debian:12 Dockerfile.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
ENV LANG=C.UTF-8

# ── Runtime + build dependencies ─────────────────────────────────────
# GStreamer 1.24 (incl. the `va` plugin = vah264enc/vapostproc in -bad), Mesa
# VA-API, gamescope (universe), PipeWire, Wayland, the Smithay/gst-wayland-display
# build deps, and the Electron/Ankama launcher runtime deps.
RUN apt-get update && apt-get install -y --no-install-recommends \
        # --- GStreamer 1.24 + plugins ---
        gstreamer1.0-tools \
        gstreamer1.0-plugins-base \
        gstreamer1.0-plugins-good \
        gstreamer1.0-plugins-bad \
        gstreamer1.0-plugins-ugly \
        gstreamer1.0-libav \
        gstreamer1.0-pipewire \
        gstreamer1.0-nice \
        libgstreamer1.0-dev \
        libgstreamer-plugins-base1.0-dev \
        libgstreamer-plugins-bad1.0-dev \
        gstreamer1.0-gl \
        # --- Mesa / VA-API (AMD) ---
        mesa-va-drivers \
        libva2 \
        libva-drm2 \
        vainfo \
        libgl1-mesa-dri \
        libegl1 \
        libgles2 \
        libgbm1 \
        # --- cage: minimal single-app wlroots compositor with XWayland (runs the
        #     X11 game fullscreen, nests under the Smithay compositor). gamescope
        #     is not packaged in Ubuntu 24.04; cage fills the same role. ---
        cage \
        # --- PipeWire (audio + screencast plumbing) ---
        pipewire \
        pipewire-pulse \
        wireplumber \
        libpipewire-0.3-0t64 \
        # --- Smithay / gst-wayland-display build + runtime deps ---
        libwayland-dev \
        libxkbcommon-dev \
        libudev-dev \
        libinput-dev \
        libgbm-dev \
        libdrm-dev \
        libegl-dev \
        libgles-dev \
        libseat-dev \
        libdisplay-info-dev \
        # --- toolchain to build the Rust GStreamer plugins ---
        build-essential \
        clang \
        pkg-config \
        cmake \
        git \
        curl \
        ca-certificates \
        libssl-dev \
        # --- node/npm: build the gstwebrtc-api browser client (build-time only) ---
        nodejs \
        npm \
        # --- hwdata: pci.ids so gst-wayland-display can name the GPU (silences a warn) ---
        hwdata \
        # --- process supervision + utils ---
        supervisor \
        procps \
        psmisc \
        net-tools \
        xdg-utils \
        dbus-x11 \
        # --- XWayland + X utils (gamescope pulls Xwayland, but be explicit) ---
        xwayland \
        x11-utils \
        x11-xserver-utils \
        # --- foundation test tools (verify compositor+gamescope+GPU before Dofus) ---
        mesa-utils \
        vulkan-tools \
        weston \
        # --- Ankama Launcher (Electron) runtime deps ---
        libgtk-3-0t64 \
        libnotify4 \
        libnss3 \
        libxss1 \
        libxtst6 \
        libasound2t64 \
        libsecret-1-0 \
        libfuse2t64 \
    && rm -rf /var/lib/apt/lists/*
# NOTE: the launcher's login browser (chromium) is deferred — on Ubuntu 24.04
# `chromium-browser` is a snap stub that can't install in a container. Added when
# the launcher is wired (Stage 1b/4) via a non-snap chromium (e.g. .deb or
# ungoogled build). Stage 1 foundation tests use vkcube/glxgears, no browser.

# ── Rust toolchain (>= 1.88 for edition 2024) via rustup ─────────────
ENV RUSTUP_HOME=/opt/rust CARGO_HOME=/opt/cargo
ENV PATH="/opt/cargo/bin:${PATH}"
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --no-modify-path --default-toolchain stable \
    && cargo --version && rustc --version \
    && cargo install cargo-c

# ── libwayland >= 1.23 (24.04 ships 1.22.0) ──────────────────────────
# smithay/gst-wayland-display needs wl_client_set_max_buffer_size at runtime
# (added in libwayland 1.23). Build over the system lib — the ABI is additive so
# mesa/cage/weston stay happy. MUST precede the gst-wayland-display build.
ARG WAYLAND_VERSION=1.23.1
RUN apt-get update && apt-get install -y --no-install-recommends \
        meson ninja-build libffi-dev libexpat1-dev libxml2-dev \
    && curl -fsSL "https://gitlab.freedesktop.org/wayland/wayland/-/releases/${WAYLAND_VERSION}/downloads/wayland-${WAYLAND_VERSION}.tar.xz" -o /tmp/wl.tar.xz \
    && mkdir -p /tmp/wl && tar -xf /tmp/wl.tar.xz -C /tmp/wl --strip-components=1 \
    && cd /tmp/wl && meson setup build --prefix=/usr -Ddocumentation=false -Dtests=false \
    && ninja -C build install && ldconfig \
    && rm -rf /tmp/wl /tmp/wl.tar.xz /var/lib/apt/lists/*

# ── Build gst-wayland-display → /usr/local/.../libgstwaylanddisplaysrc.so ─
ARG GST_WAYLAND_DISPLAY_REF=stable
RUN git clone --depth 1 --branch "${GST_WAYLAND_DISPLAY_REF}" \
        https://github.com/games-on-whales/gst-wayland-display.git /tmp/gwd \
    && cd /tmp/gwd \
    && cargo cinstall --prefix=/usr/local \
    && rm -rf /tmp/gwd /opt/cargo/registry \
    && ldconfig
# The plugin lands in /usr/local/lib/.../gstreamer-1.0/; expose it to GStreamer.
ENV GST_PLUGIN_PATH=/usr/local/lib/x86_64-linux-gnu/gstreamer-1.0:/usr/local/lib/gstreamer-1.0

# ── webrtcsink (gst-plugins-rs) + signalling server + gstwebrtc-api client ──
# gst-plugins-rs 0.14 needs only GStreamer >= 1.22 (builds against the system
# 1.24 here). 0.14 specifically over 0.13: 0.13's webrtcsink crashes (GLib bad
# alloc) when a producer carries BOTH a video and an audio stream -- a discovery
# race fixed in 0.14. Confirmed on this host.
#   - gst-plugin-webrtc  -> webrtcsink element (libgstrswebrtc.so)
#   - gst-webrtc-signalling-server binary (offer/answer broker over WebSocket)
#   - gstwebrtc-api -> the browser JS the web client loads (built via webpack);
#     copied to a version-agnostic name so the client never pins the version.
ARG GST_PLUGINS_RS_REF=0.14
RUN git clone --depth 1 --branch "${GST_PLUGINS_RS_REF}" \
        https://gitlab.freedesktop.org/gstreamer/gst-plugins-rs.git /tmp/gpr \
    && cd /tmp/gpr/net/webrtc \
    && cargo cinstall -p gst-plugin-webrtc --prefix=/usr/local \
    && cargo build --release -p gst-plugin-webrtc-signalling --bin gst-webrtc-signalling-server \
    && install -m 0755 /tmp/gpr/target/release/gst-webrtc-signalling-server /usr/local/bin/ \
    && cd /tmp/gpr/net/webrtc/gstwebrtc-api \
    && npm install \
    && npm run build \
    && mkdir -p /opt/gstwebrtc-api \
    && cp "$(ls dist/gstwebrtc-api-*.min.js | head -1)" /opt/gstwebrtc-api/gstwebrtc-api.min.js \
    && ldconfig \
    && rm -rf /tmp/gpr /opt/cargo/registry ~/.npm

# ── Chromium for the launcher's OAuth/2FA login ──────────────────────
# Ubuntu 24.04's `chromium` is a snap stub (can't run in a container), so install
# Google Chrome's real .deb from Google's apt repo and wrap it as `chromium`
# (adds --no-sandbox, required in Docker; strips inherited LD_PRELOAD).
# Also install plain PulseAudio here (kept out of the base layer to preserve the
# cached cargo/npm layers): PipeWire needs dbus/logind and crashes headless, so
# the audio program uses pulseaudio + a null sink instead.
# openbox: lightweight WM for the rootful-Xwayland session (cage segfaults running
# the Electron launcher, so session.sh uses Xwayland-rootful + openbox instead).
# xdotool: type host-clipboard text into the focused X window (clipboard paste;
# webrtcsink has no clipboard sync). openbox = WM for the rootful-Xwayland session.
RUN apt-get update && apt-get install -y --no-install-recommends \
        gnupg pulseaudio pulseaudio-utils openbox xdotool \
    && curl -fsSL https://dl.google.com/linux/linux_signing_key.pub | gpg --dearmor -o /usr/share/keyrings/google-chrome.gpg \
    && echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] http://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list \
    && apt-get update && apt-get install -y --no-install-recommends google-chrome-stable \
    && rm -rf /var/lib/apt/lists/* \
    && printf '#!/bin/bash\nunset LD_PRELOAD\nexec /usr/bin/google-chrome-stable --no-sandbox --disable-dev-shm-usage "$@"\n' > /usr/local/bin/chromium \
    && chmod +x /usr/local/bin/chromium

# ── Non-root user (mirrors the debian image's `dofus` user/uid) ──────
# Ubuntu 24.04 ships a default `ubuntu` user/group at UID/GID 1000 — remove it so
# `dofus` can take 1000 (matches the host mapping). Fail loudly if creation fails.
ARG USER_ID=1000
ARG GROUP_ID=1000
RUN ( userdel -r ubuntu 2>/dev/null || true ) \
    && ( groupdel ubuntu 2>/dev/null || true ) \
    && groupadd -g ${GROUP_ID} dofus \
    && useradd -m -s /bin/bash -u ${USER_ID} -g ${GROUP_ID} dofus \
    && groupadd -f render && groupadd -f video && groupadd -f input \
    && usermod -aG render,video,input dofus

# ── Ankama Launcher AppImage (extracted, like the debian image) ──────
ARG LAUNCHER_URL="https://launcher.cdn.ankama.com/installers/production/Ankama%20Launcher-Setup-x86_64.AppImage"
RUN curl -fsSL "${LAUNCHER_URL}" -o /opt/ankama-launcher.AppImage \
    && chmod +x /opt/ankama-launcher.AppImage \
    && cd /opt \
    && ./ankama-launcher.AppImage --appimage-extract \
    && mv squashfs-root ankama-launcher-extracted \
    && rm -f ankama-launcher.AppImage \
    && chown -R dofus:dofus /opt/ankama-launcher-extracted

# ── Backend scripts + supervisor config ──────────────────────────────
COPY backends/webrtc/ /opt/webrtc/
RUN chmod +x /opt/webrtc/*.sh \
    && install -m 0644 /opt/webrtc/supervisord.conf /etc/supervisor/supervisord.conf \
    && mkdir -p /etc/supervisor/conf.d \
    && cp /opt/webrtc/supervisor/*.conf /etc/supervisor/conf.d/ \
    && mkdir -p /var/log/supervisor /run/user/${USER_ID} \
    && chown -R dofus:dofus /run/user/${USER_ID} /opt/webrtc

EXPOSE 8080
ENTRYPOINT ["/opt/webrtc/entrypoint.sh"]
