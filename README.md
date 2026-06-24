# Dofus Container

Ejecuta el launcher y el juego **Dofus** dentro de un contenedor Docker, con acceso remoto al escritorio a través del navegador usando **TigerVNC + noVNC**, monitorización básica y redirección de audio al navegador.

## Características

- Escritorio completo con **Openbox** + **TigerVNC** + **noVNC** accesible desde el navegador.
- **Ankama Launcher** y Dofus funcionando en un entorno aislado.
- **Navegador Chromium** incluido dentro del contenedor para logins OAuth/2FA/captcha del launcher.
- **Audio** del juego redirigido al navegador vía WebSocket PCM (baja latencia) y stream MP3 legacy.
- Panel de **monitorización** de recursos del contenedor.
- Soporte opcional de **GPU** (NVIDIA, AMD/Intel).
- Variables de entorno configurables y mapeo de UID/GID.
- Healthcheck integrado.

## Requisitos

- Docker Engine >= 24.0
- Docker Compose >= 2.20 (plugin `docker compose` o binario `docker-compose`)
- Para GPU NVIDIA: [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html) instalado en el host.
- Para GPU AMD/Intel: grupos `video` y `render` del host (ver sección GPU).

## Estructura del proyecto

```
.
├── Dockerfile
├── docker-compose.yml
├── entrypoint.sh
├── .env.example
├── README.md
├── backends/               # Backends de streaming
│   └── vnc/                # Backend VNC con audio nativo
│       ├── audio/          # Servidores de audio (HTTP MP3 + WebSocket PCM)
│       ├── gateway/        # Gateway unificado VNC + audio
│       ├── kasmvnc/        # Arranque de KasmVNC (legacy)
│       ├── novnc/          # Cliente web noVNC
│       ├── tigervnc/       # Arranque de TigerVNC
│       └── ui/             # Interfaz web unificada
├── monitor/                # Panel de monitorización Flask
├── scripts/                # Scripts de arranque y utilidades
│   ├── healthcheck.sh
│   ├── start-launcher.sh
│   ├── setup-gpu.sh
│   └── supervisor/         # Configuración de Supervisor
└── .github/workflows/      # CI/CD (opcional)
```

## Uso rápido

1. Clona el repositorio y entra en la carpeta.
2. Copia el archivo de ejemplo de variables:
   ```bash
   cp .env.example .env
   ```
3. (Opcional) Edita `.env` para cambiar la contraseña de VNC, la resolución, etc.
4. Construye y levanta el contenedor:
   ```bash
   docker compose up -d --build
   ```
5. Abre en el navegador:
   - Escritorio remoto: `http://localhost:8080`
   - Panel de monitorización: `http://localhost:5000`
   - Audio legacy: `http://localhost:3000` (solo en modo `VNC_BACKEND=kasmvnc`)
6. Inicia sesión en el launcher de Ankama y lanza Dofus.
   - Si el launcher pide abrir un navegador (OAuth/2FA/captcha), el contenedor incluye Chromium y se abrirá automáticamente dentro del escritorio virtual.

## Configuración

Todas las opciones se definen en el archivo `.env`:

| Variable | Descripción | Por defecto |
|----------|-------------|-------------|
| `USER_ID` | UID del usuario `dofus` dentro del contenedor | `1000` |
| `GROUP_ID` | GID del usuario `dofus` dentro del contenedor | `1000` |
| `RESOLUTION` | Resolución del escritorio virtual | `1920x1080` |
| `DISPLAY_NUM` | Número de display X11 | `1` |
| `VNC_PASSWORD` | Contraseña del VNC | `dofus123` |
| `VNC_PORT` | Puerto del VNC/web | `8080` |
| `VNC_BACKEND` | Backend VNC: `tigervnc` (default), `native` (alias), `kasmvnc` (legacy) | `tigervnc` |
| `KASM_INTERNAL_PORT` | Puerto interno de KasmVNC en modo `kasmvnc` | `8081` |
| `RFB_PORT` | Puerto RFB de TigerVNC | `5901` |
| `AUDIO_PORT` | Puerto del stream de audio legacy MP3 | `3000` |
| `AUDIO_WS_PORT` | Puerto interno del audio nativo por WebSocket | `3001` |
| `AUDIO_SAMPLE_RATE` | Frecuencia de muestreo del audio | `44100` |
| `AUDIO_BITRATE` | Bitrate del stream MP3 | `128k` |
| `LAUNCHER_DELAY` | Segundos de espera antes de lanzar el launcher | `5` |
| `ENABLE_GPU` | Tipo de GPU: `auto`, `nvidia`, `amd`, `intel`, `none` | `auto` |

### Mapeo de UID/GID

Si montas un volumen bind de `/home/dofus` o quieres que los archivos generados pertenezcan a tu usuario del host, ajusta `USER_ID` y `GROUP_ID`:

```bash
USER_ID=$(id -u)
GROUP_ID=$(id -g)
```

El `entrypoint.sh` modificará el usuario interno `dofus` para que coincida.

### GPU

#### NVIDIA

Descomenta en `docker-compose.yml` la sección `deploy.resources.reservations.devices` y asegúrate de que el host tiene `nvidia-container-toolkit`.

#### AMD / Intel

Descomenta la sección `devices` y `group_add` en `docker-compose.yml`. Ajusta los GIDs a los de tu host:

```bash
getent group video
getent group render
```

## Audio en el navegador

TigerVNC no transporta audio. Este proyecto añade audio nativo por WebSocket dentro de la misma página web que el escritorio.

### Modo `tigervnc` (por defecto)

En este modo un gateway unifica VNC y audio en el puerto `VNC_PORT` (8080):

1. TigerVNC sirve el escritorio por el puerto RFB (5901 por defecto).
2. noVNC se conecta al gateway por WebSocket en `/websockify`.
3. PulseAudio crea un sink virtual `dofus_null`.
4. ffmpeg codifica el monitor del sink a PCM 16-bit estéreo.
5. Un servidor WebSocket (`audio-ws`) sirve el audio con baja latencia.
6. El gateway expone el audio en `http://localhost:8080/audio-ws` y la interfaz unificada en `/`.

Para escuchar el audio:

1. Abre `http://localhost:8080/` en el navegador.
2. Introduce la contraseña de TigerVNC cuando lo pida.
3. Pulsa **Activar audio nativo** en la barra superior (los navegadores bloquean el autoplay).
4. El audio del juego se reproduce en la misma pestaña.

También se mantiene el stream legacy MP3 en `http://localhost:3000/stream.mp3`.

### Modo `kasmvnc` (legacy)

Si prefieres el comportamiento anterior, establece `VNC_BACKEND=kasmvnc`:

1. KasmVNC escucha directamente en `VNC_PORT`.
2. El servidor Flask sirve el stream MP3 en `http://localhost:3000/stream.mp3`.
3. Abre `http://localhost:3000/` y pulsa **Play**.

## Solución de problemas

### Pantalla negra en el navegador

- Espera unos segundos; el launcher tarda en iniciarse.
- Revisa los logs: `docker compose logs -f dofus`.
- Comprueba que `tigervnc` y `vnc-gateway` estén `RUNNING`: `docker compose exec dofus supervisorctl status`.

### El launcher no arranca

- Revisa `/var/log/supervisor/launcher.log` dentro del contenedor.
- Asegúrate de que la contraseña de VNC no contiene caracteres problemáticos para `su -c`.

### No hay audio

- Verifica que el servicio `audio` esté `RUNNING`: `docker exec dofus supervisorctl status`.
- Comprueba que el sink `dofus_null` existe:
  ```bash
  docker exec --user dofus -e XDG_RUNTIME_DIR=/run/user/1000 \
    dofus pactl list sinks short
  ```
- Asegúrate de haber pulsado **Play** en `http://localhost:3000/`.

### Permisos incorrectos en volúmenes

- Ajusta `USER_ID` y `GROUP_ID` en `.env` a los de tu usuario host.
- Borra el volumen y vuelve a crear el contenedor:
  ```bash
  docker compose down -v
  docker compose up -d --build
  ```

## Desarrollo

### Construir la imagen manualmente

```bash
docker build -t dofus-base .
```

### Ejecutar con docker run

```bash
docker run -d \
  --name dofus \
  -p 8080:8080 \
  -p 5000:5000 \
  -p 3000:3000 \
  --shm-size=2gb \
  -e VNC_PASSWORD=tu_clave \
  dofus-base
```

### Ver logs

```bash
docker compose logs -f dofus
```

## CI/CD

Puedes usar el workflow de GitHub Actions incluido en `.github/workflows/docker-build.yml` para construir y publicar la imagen automáticamente. Edita las variables de registro y nombre de imagen según tus necesidades.

## Licencia

Este proyecto se proporciona como ejemplo educativo. Dofus, Ankama Launcher y sus activos son propiedad de Ankama. Úsalos bajo sus términos de servicio.
