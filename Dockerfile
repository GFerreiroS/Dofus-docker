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
    && rm -rf /var/lib/apt/lists/*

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

ENV BROWSER=/usr/bin/chromium

# Asegurar que hay un .desktop para que xdg-open abra Chromium
RUN mkdir -p /usr/share/applications && \
    printf '[Desktop Entry]\nName=Chromium\nExec=/usr/bin/chromium --no-sandbox --disable-setuid-sandbox %%u\nType=Application\nTerminal=false\nIcon=chromium\nCategories=Network;WebBrowser;\nMimeType=x-scheme-handler/http;x-scheme-handler/https;\n' \
    > /usr/share/applications/chromium.desktop

# ── GPU drivers (AMD/Intel/Mesa) ─────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    mesa-va-drivers \
    mesa-vdpau-drivers \
    libgl1-mesa-glx \
    libgl1-mesa-dri \
    libglx-mesa0 \
    mesa-utils \
    pciutils \
    && rm -rf /var/lib/apt/lists/*

# ── KasmVNC v1.4.0 (Debian Bookworm amd64) ──────────────────────────
ARG KASMVNC_VERSION=1.4.0
RUN wget -q "https://github.com/kasmtech/KasmVNC/releases/download/v${KASMVNC_VERSION}/kasmvncserver_bookworm_${KASMVNC_VERSION}_amd64.deb" \
        -O /tmp/kasmvncserver.deb \
    && apt-get update \
    && apt-get install -y --no-install-recommends /tmp/kasmvncserver.deb \
    && rm -f /tmp/kasmvncserver.deb \
    && rm -rf /var/lib/apt/lists/*

# ── Non-root user ────────────────────────────────────────────────────
ARG USER_ID=1000
ARG GROUP_ID=1000
RUN groupadd -g ${GROUP_ID} dofus \
    && (groupadd -f video 2>/dev/null || true) \
    && (groupadd -f render 2>/dev/null || true) \
    && useradd -m -s /bin/bash -u ${USER_ID} -g ${GROUP_ID} dofus \
    && usermod -a -G ssl-cert,video,render dofus

# ── Directories ──────────────────────────────────────────────────────
RUN mkdir -p /home/dofus/.vnc /opt/scripts /opt/ankama-launcher /run/dbus \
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

# ── Scripts ──────────────────────────────────────────────────────────
COPY scripts/xstartup /home/dofus/.vnc/xstartup
COPY scripts/kasmvnc.yaml /home/dofus/.vnc/kasmvnc.yaml
COPY scripts/kasmvnc-setpasswd.sh /opt/scripts/kasmvnc-setpasswd.sh
COPY scripts/start-dbus.sh /opt/scripts/start-dbus.sh
COPY scripts/setup-gpu.sh /opt/scripts/setup-gpu.sh
COPY scripts/start-kasmvnc.sh /opt/scripts/start-kasmvnc.sh
COPY scripts/start-launcher.sh /opt/scripts/start-launcher.sh
COPY scripts/healthcheck.sh /opt/scripts/healthcheck.sh
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /home/dofus/.vnc/xstartup /entrypoint.sh \
    /opt/scripts/kasmvnc-setpasswd.sh /opt/scripts/start-dbus.sh \
    /opt/scripts/setup-gpu.sh /opt/scripts/start-kasmvnc.sh \
    /opt/scripts/start-launcher.sh /opt/scripts/healthcheck.sh \
    && chown -R dofus:dofus /home/dofus/.vnc

# ── Default VNC password (change at runtime with VNC_PASSWORD) ───────
RUN su - dofus -c "/opt/scripts/kasmvnc-setpasswd.sh dofus123"

# ── Monitoring tools ─────────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    procps \
    htop \
    && rm -rf /var/lib/apt/lists/*

RUN pip3 install --break-system-packages --no-cache-dir psutil flask

# ── Monitor application ──────────────────────────────────────────────
COPY monitor /opt/monitor
RUN chown -R dofus:dofus /opt/monitor

# ── Audio streaming server ───────────────────────────────────────────
COPY audio /opt/audio
RUN chown -R dofus:dofus /opt/audio

# ── Supervisor configuration ─────────────────────────────────────────
COPY scripts/supervisor/supervisord.conf /etc/supervisor/supervisord.conf
COPY scripts/supervisor/*.conf /etc/supervisor/conf.d/
RUN mkdir -p /var/log/supervisor /var/run

# ── Healthcheck ──────────────────────────────────────────────────────
COPY scripts/healthcheck.sh /opt/scripts/healthcheck.sh
RUN chmod +x /opt/scripts/healthcheck.sh

EXPOSE 8080 5000 3000

HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD /opt/scripts/healthcheck.sh

ENTRYPOINT ["/entrypoint.sh"]
