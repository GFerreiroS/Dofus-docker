FROM debian:12-slim

ENV DEBIAN_FRONTEND=noninteractive

# ── System packages ──────────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    xvfb \
    x11-utils \
    x11-xserver-utils \
    openbox \
    dbus-x11 \
    dbus \
    pulseaudio \
    pulseaudio-utils \
    libpulse0 \
    ffmpeg \
    xdg-utils \
    wget \
    ca-certificates \
    curl \
    supervisor \
    procps \
    net-tools \
    xterm \
    expect \
    tigervnc-common \
    tigervnc-standalone-server \
    && rm -rf /var/lib/apt/lists/*

# ── Low-latency PulseAudio daemon config (system default) ────────────
RUN mkdir -p /etc/pulse && \
    printf 'daemonize = no\nfail = yes\nallow-module-loading = yes\nallow-exit = yes\nuse-pid-file = yes\nsystem-instance = no\nlocal-server-type = user\nenable-shm = yes\nenable-memfd = yes\nshm-size-bytes = 0\nlock-memory = no\ncpu-limit = no\nhigh-priority = yes\nnice-level = -5\n; realtime-scheduling requires CAP_SYS_NICE which we may not have\n; realtime-scheduling = yes\n; realtime-priority = 5\nexit-idle-time = -1\nscache-idle-time = 20\ndl-search-path = /usr/lib/pulse-16.1+dfsg1/modules\nload-default-script-file = yes\ndefault-script-file = /etc/pulse/default.pa\nlog-target = auto\nlog-level = notice\nlog-meta = no\nlog-time = no\nlog-backtrace = 0\nresample-method = speex-float-0\navoid-resampling = true\nenable-remixing = yes\nremixing-use-all-sink-channels = yes\ndefault-fragments = 4\ndefault-fragment-size-msec = 25\ndefault-sample-rate = 44100\nalternate-sample-rate = 48000\n' > /etc/pulse/daemon.conf

# ── Electron / GTK dependencies + navegador interno ──────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    libgtk-3-0 \
    libnotify4 \
    libnss3 \
    libxss1 \
    libxtst6 \
    libgbm1 \
    libdrm2 \
    libasound2 \
    libglib2.0-0 \
    libsecret-1-0 \
    chromium \
    chromium-sandbox \
    && rm -rf /var/lib/apt/lists/*

ENV BROWSER=/usr/local/bin/chromium

# Chromium's sandbox requires privileges that are not available inside a
# default Docker container. Provide a wrapper that disables the sandbox and
# a .desktop entry so xdg-open / the launcher use it automatically.
RUN mkdir -p /usr/local/bin /usr/share/applications && \
    printf '#!/bin/bash\n# Strip VirtualGL interposition inherited from the vglrun-wrapped launcher;\n# Chromium does its own GPU handling and crashes under the VGL faker.\nunset LD_PRELOAD VGL_DISPLAY VGL_READBACK VGL_FPS\nexec /usr/bin/chromium --no-sandbox --disable-setuid-sandbox "$@"\n' \
    > /usr/local/bin/chromium && \
    chmod +x /usr/local/bin/chromium && \
    printf '[Desktop Entry]\nName=Chromium\nExec=/usr/local/bin/chromium %%u\nType=Application\nTerminal=false\nIcon=chromium\nCategories=Network;WebBrowser;\nMimeType=x-scheme-handler/http;x-scheme-handler/https;\n' \
    > /usr/share/applications/chromium.desktop

# ── Non-root user (before VirtualGL which needs vglusers group) ───────
ARG USER_ID=1000
ARG GROUP_ID=1000
RUN groupadd -g ${GROUP_ID} dofus 2>/dev/null || true \
    && groupadd -f video 2>/dev/null || true \
    && groupadd -f render 2>/dev/null || true \
    && groupadd -f vglusers 2>/dev/null || true \
    && (id -u dofus 2>/dev/null || useradd -m -s /bin/bash -u ${USER_ID} -g ${GROUP_ID} dofus) \
    && usermod -aG ssl-cert,video,render,vglusers dofus 2>/dev/null || true

# ── GPU drivers (AMD/Intel/Mesa) + Xorg for VirtualGL ───────────────
RUN apt-get update \
    && apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" udev \
    ; rm -f /var/lib/dpkg/info/udev.postinst \
    ; dpkg --configure -a \
    && apt-get install -y --no-install-recommends \
    mesa-va-drivers \
    mesa-vdpau-drivers \
    libgl1-mesa-glx \
    libgl1-mesa-dri \
    libglx-mesa0 \
    mesa-utils \
    mesa-vulkan-drivers \
    vulkan-tools \
    pciutils \
    xserver-xorg-core \
    xserver-xorg-video-amdgpu \
    xserver-xorg-video-dummy \
    xserver-xorg-input-libinput \
    x11vnc \
    passt \
    && rm -rf /var/lib/apt/lists/*
# passt provides `pasta`: runs the Ankama launcher in a private network
# namespace (opt-in ZAAP_ISOLATE=1) so its hardcoded Zaap IPC ports
# 26116/26117 are per-instance under network_mode: host — see
# scripts/ankama-launcher.sh and docs/multi-instance-sunshine.md.

# ── VirtualGL (GPU-accelerated OpenGL for remote displays) ──────────
ARG VIRTUALGL_VERSION=3.1.4
RUN wget -q --tries=5 --retry-connrefused "https://github.com/VirtualGL/VirtualGL/releases/download/${VIRTUALGL_VERSION}/virtualgl_${VIRTUALGL_VERSION}_amd64.deb" \
        -O /tmp/virtualgl.deb \
    && apt-get update \
    && apt-get install -y --no-install-recommends /tmp/virtualgl.deb libglu1-mesa \
    && rm -f /tmp/virtualgl.deb \
    && rm -rf /var/lib/apt/lists/* \
    && usermod -aG vglusers dofus 2>/dev/null || true

# ── Headless Xorg config (GPU-backed display :0) ────────────────────
# Generated at runtime by /opt/core/x11/start-xorg.sh based on lspci detection
RUN mkdir -p /etc/X11/xorg.conf.d

# ── KasmVNC v1.4.0 (Debian Bookworm amd64) ──────────────────────────
ARG KASMVNC_VERSION=1.4.0
RUN wget -q "https://github.com/kasmtech/KasmVNC/releases/download/v${KASMVNC_VERSION}/kasmvncserver_bookworm_${KASMVNC_VERSION}_amd64.deb" \
        -O /tmp/kasmvncserver.deb \
    && apt-get update \
    && apt-get install -y --no-install-recommends /tmp/kasmvncserver.deb \
    && rm -f /tmp/kasmvncserver.deb \
    && rm -rf /var/lib/apt/lists/*

# ── noVNC client (used by TigerVNC backend) ─────────────────────────
ARG NOVNC_VERSION=1.5.0
RUN mkdir -p /opt/core/web/novnc \
    && wget -q "https://github.com/novnc/noVNC/archive/v${NOVNC_VERSION}.tar.gz" -O /tmp/novnc.tar.gz \
    && tar -xzf /tmp/novnc.tar.gz -C /tmp \
    && mv /tmp/noVNC-${NOVNC_VERSION}/* /opt/core/web/novnc/ \
    && rm -rf /tmp/novnc.tar.gz /tmp/noVNC-${NOVNC_VERSION}

# ── Sunshine (GPU-encoded streaming backend; connect with Moonlight) ─
# Pinned to the last KNOWN-GOOD release for mouse input. v2025.628.4510 (the
# previous pin) introduced a pointer-coordinate scaling regression in
# input.cpp::passthrough() that confines the Moonlight cursor to a quadrant /
# pins it to a corner — LizardByte/Sunshine#4273, STILL OPEN as of 2026-06, no
# released fix, present in every release since. So "use the latest" does NOT
# help, and it's a code bug (not OS) so debian:13 wouldn't help either.
# v2025.122.141614 is the last release before the regression and still ships a
# bookworm .deb, so we stay on debian:12. Override SUNSHINE_DEB_URL if needed.
ARG SUNSHINE_VERSION=v2025.122.141614
ARG SUNSHINE_DEB_URL="https://github.com/LizardByte/Sunshine/releases/download/${SUNSHINE_VERSION}/sunshine-debian-bookworm-amd64.deb"
RUN wget -q "${SUNSHINE_DEB_URL}" -O /tmp/sunshine.deb \
    && apt-get update \
    && apt-get install -y --no-install-recommends /tmp/sunshine.deb \
    && rm -f /tmp/sunshine.deb \
    && rm -rf /var/lib/apt/lists/*

# ── Directories ──────────────────────────────────────────────────────
RUN mkdir -p /home/dofus/.vnc /opt/ankama-launcher /run/dbus \
    && chown -R dofus:dofus /home/dofus

# ── Ankama Launcher AppImage ─────────────────────────────────────────
ARG LAUNCHER_URL="https://launcher.cdn.ankama.com/installers/production/Ankama%20Launcher-Setup-x86_64.AppImage"
RUN wget -q "${LAUNCHER_URL}" -O /opt/ankama-launcher.AppImage \
    && chmod +x /opt/ankama-launcher.AppImage \
    && cd /opt \
    && ./ankama-launcher.AppImage --appimage-extract \
    && mv squashfs-root ankama-launcher-extracted \
    && rm -f ankama-launcher.AppImage \
    && chown -R dofus:dofus /opt/ankama-launcher-extracted

# ── Core + backend trees → /opt ──────────────────────────────────────
# The Core (launcher/x11/audio/web/gpu/monitoring) is backend-agnostic; each
# backend is self-contained under /opt/backends/<name>/. noVNC was downloaded to
# /opt/core/web/novnc above; COPY merges the rest of the web assets in.
COPY core /opt/core
COPY backends /opt/backends

# Fixed-location installs (xstartup/kasmvnc.yaml in ~/.vnc, launcher in PATH).
COPY core/x11/xstartup /home/dofus/.vnc/xstartup
COPY backends/kasmvnc/kasmvnc.yaml /home/dofus/.vnc/kasmvnc.yaml
COPY core/launcher/ankama-launcher.sh /usr/local/bin/ankama-launcher
COPY core/launcher/ankama-launcher.desktop /usr/share/applications/ankama-launcher.desktop
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh /home/dofus/.vnc/xstartup /usr/local/bin/ankama-launcher \
    /opt/core/healthcheck.sh \
    /opt/core/dbus/start-dbus.sh \
    /opt/core/gpu/setup-gpu.sh \
    /opt/core/x11/start-xorg.sh /opt/core/x11/start-openbox.sh \
    /opt/core/audio/start-pulse.sh /opt/core/audio/websocket_audio.py \
    /opt/core/audio/http_audio.py /opt/core/audio/pulse.py \
    /opt/core/web/gateway.py \
    /opt/backends/tigervnc/start.sh /opt/backends/tigervnc/setpasswd.sh \
    /opt/backends/kasmvnc/start.sh /opt/backends/kasmvnc/setpasswd.sh \
    /opt/backends/x11vnc/start.sh \
    /opt/backends/sunshine/start.sh \
    && chown -R dofus:dofus /opt/core /opt/backends /home/dofus/.vnc

# ── Default VNC password (change at runtime with VNC_PASSWORD) ───────
RUN su - dofus -c "/opt/backends/kasmvnc/setpasswd.sh dofus123"

# ── Monitoring tools ─────────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    procps \
    htop \
    && rm -rf /var/lib/apt/lists/*

RUN pip3 install --break-system-packages --no-cache-dir psutil flask websockets aiohttp

# NOTE: The WebRTC backend runs from its OWN image (backends/webrtc/Dockerfile,
# ubuntu:24.04). The old in-image Selkies-GStreamer install was removed when the
# backend was rewritten as gst-wayland-display + webrtcsink. See docs/webrtc.md.

# ── Supervisor configuration ─────────────────────────────────────────
# Core/shared program confs live in core/supervisor/; each IN-IMAGE backend ships
# its own under backends/<name>/supervisor/. All land in conf.d/; entrypoint.sh
# toggles autostart per backend. NOTE: webrtc is intentionally excluded — it runs
# from its own image (backends/webrtc/Dockerfile) and its supervisor confs target
# /opt/webrtc/* which don't exist here. Adding a new in-image backend = add its
# conf to the line below.
COPY core/supervisor/supervisord.conf /etc/supervisor/supervisord.conf
COPY core/supervisor/*.conf /etc/supervisor/conf.d/
COPY backends/tigervnc/supervisor/tigervnc.conf \
     backends/kasmvnc/supervisor/kasmvnc.conf \
     backends/x11vnc/supervisor/x11vnc.conf \
     backends/sunshine/supervisor/sunshine.conf \
     /etc/supervisor/conf.d/
RUN mkdir -p /var/log/supervisor /var/run

# 8080 VNC web, 5000 monitor, 3000/3001 audio.
# Sunshine: 47984/47989/47990(web UI)/48010 tcp, 47998-48000/48002/48010 udp.
EXPOSE 8080 5000 3000 3001 47984 47989 47990 48010 47998/udp 47999/udp 48000/udp 48002/udp 48010/udp

HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD /opt/core/healthcheck.sh

ENTRYPOINT ["/entrypoint.sh"]
