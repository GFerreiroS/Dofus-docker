# Dofus Container

Ejecuta el launcher y el juego **Dofus** dentro de un contenedor Docker, con acceso remoto al escritorio a través del navegador usando **KasmVNC**, monitorización básica y redirección de audio al navegador.

## Características

- Escritorio completo con **Openbox** + **KasmVNC** accesible desde el navegador.
- **Ankama Launcher** y Dofus funcionando en un entorno aislado.
- **Navegador Chromium** incluido dentro del contenedor para logins OAuth/2FA/captcha del launcher.
- **Audio** del juego redirigido al navegador vía stream MP3 (PulseAudio + ffmpeg + Flask).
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
├── audio/                  # Servidor de audio Flask + plantilla del reproductor
├── monitor/                # Panel de monitorización Flask
├── scripts/                # Scripts de arranque y utilidades
│   ├── healthcheck.sh
│   ├── start-kasmvnc.sh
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
   - Reproductor de audio: `http://localhost:3000`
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
| `VNC_PORT` | Puerto del VNC | `8080` |
| `AUDIO_PORT` | Puerto del stream de audio | `3000` |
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

KasmVNC 1.4.0 no incluye soporte de audio nativo en su paquete Debian. Este proyecto usa un servidor de audio propio:

1. PulseAudio crea un sink virtual `dofus_null`.
2. El juego envía el audio a ese sink.
3. ffmpeg codifica el monitor del sink a MP3.
4. Un servidor Flask sirve el stream en `http://localhost:3000/stream.mp3`.

Para escuchar el audio:

1. Abre `http://localhost:3000/` en el navegador.
2. Pulsa **Play** en el reproductor (los navegadores bloquean el autoplay).
3. El audio del juego se reproduce en esa pestaña.

## Solución de problemas

### Pantalla negra en el navegador

- Espera unos segundos; el launcher tarda en iniciarse.
- Revisa los logs: `docker compose logs -f dofus`.
- Comprueba que KasmVNC está saludable: `docker compose ps`.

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
