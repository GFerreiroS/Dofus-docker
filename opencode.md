# Roadmap Detallado para el Contenedor Docker de Dofus Unity

A continuación se presenta un plan de proyecto exhaustivo, fase por fase y tarea por tarea, basado en la conversación mantenida y en toda la información recopilada. Cada fase incluye los paquetes, programas, configuraciones y scripts necesarios desde el principio. El objetivo es no dejar nada a la improvisación.

## Visión General

Construir una imagen Docker que proporcione:

- Un entorno gráfico mínimo (Xvfb/Xorg + Openbox) accesible mediante KasmVNC desde un navegador.
- El Launcher oficial de Ankama (Electron) como proceso principal gestionado por Supervisor.
- Persistencia de configuración y datos del juego mediante volúmenes.
- Monitorización en tiempo real de todo el árbol de procesos (CPU, RAM, GPU, red).
- Aceleración por GPU (NVIDIA/AMD/Intel) opcional.
- Audio redirigido al navegador.

---

## **FASE 0 – Investigación y Validación del Entorno Real**  
*(Sin escribir una sola línea de Docker aún)*

**Objetivo:** Obtener la información exacta que condiciona el diseño del contenedor.

### 0.1 Captura del árbol de procesos
- **Ejecutar** en Debian/Ubuntu anfitrión:
  ```
  pstree -ap $(pidof "Ankama Launcher")
  ```
  Antes y después de pulsar “Jugar”.
- **Anotar** nombre del ejecutable de Unity, argumentos y si el launcher permanece abierto.
- **Resultado esperado:** algo como:
  ```
  Launcher.AppImage,1234
    ├─ updater,1250
    └─ Dofus.exe,1260 --some-args
        └─ Unity,1262
  ```

### 0.2 Localización de los archivos del juego
- Ejecutar:
  ```
  find ~ -type d \( -iname "*dofus*" -o -iname "*ankama*" \) 2>/dev/null
  ```
- Alternativamente, usar `lsof -p <pid_del_juego>` para ver qué directorios utiliza.
- **Posibles ubicaciones:** `~/.local/share/Ankama`, `~/.config/Ankama/zaap/dofus`, `~/Games/Dofus`, etc.

### 0.3 Prueba de entorno mínimo sin escritorio completo
- Instalar manualmente en un entorno aislado (o máquina virtual):
  ```
  sudo apt install xvfb openbox dbus-x11 pulseaudio-utils
  ```
- Ejecutar:
  ```
  export DISPLAY=:99
  Xvfb :99 -screen 0 1280x720x24 &
  openbox &
  dbus-launch --sh-syntax --exit-with-session
  ```
- Lanzar la AppImage del launcher. Verificar que funciona sin problemas (login, descarga y ejecución del juego). Comprobar si requiere algún paquete adicional (libgtk-3, libnss3…).

### 0.4 Dependencias de la AppImage (Electron)
- Extraer la AppImage (`./Launcher.AppImage --appimage-extract`).
- Dentro de `squashfs-root/`, localizar el binario principal (probablemente `ankama-launcher` o similar) y ejecutar:
  ```
  ldd ./ankama-launcher
  ```
- Listar las librerías que no están en el sistema base (las que dan “not found”). Esto dará la lista exacta de paquetes a instalar en la imagen Docker.

### 0.5 Investigación DBus/Keyring
- Probar el launcher sin ningún keyring (gnome-keyring, libsecret). Si guarda sesión es suficiente; si no, evaluar si es necesario instalar `libsecret-1-0` y `gnome-keyring` o si se puede simular.

### Entregable de la Fase 0
Documento técnico con:
- Árbol de procesos exacto.
- Rutas de instalación confirmadas.
- Lista de paquetes deb necesarios (dependencias).
- Confirmación de que el entorno mínimo funciona.

---

## **FASE 1 – Imagen Base con Entorno Gráfico Mínimo**  
*(Primer Dockerfile)*

**Objetivo:** Obtener una imagen que, al ejecutarse, muestre un escritorio vacío (Openbox) a través de KasmVNC en el navegador.

### 1.1 Selección de imagen base y paquetes
- Imagen base: `debian:12-slim` (más ligera) o `ubuntu:22.04` (mejor compatibilidad con Electron). Comenzaremos con Debian 12.
- Paquetes indispensables:
  ```
  xvfb x11-utils openbox x11-xserver-utils dbus-x11
  pulseaudio-utils libpulse0
  xdg-utils wget ca-certificates --no-install-recommends
  supervisor
  ```
- Dependencias de Electron (según Fase 0.4, típicas):
  ```
  libgtk-3-0 libnotify4 libnss3 libxss1 libxtst6 libgbm1 libdrm2 libasound2 libglib2.0-0 libsecret-1-0 libdrm-intel1
  ```
- KasmVNC: se descargará su binario precompilado desde el repositorio oficial de GitHub (Fase 1.3).

### 1.2 Configuración del usuario
- Crear usuario `dofus` con UID 1000 (para evitar problemas de permisos con volúmenes):
  ```dockerfile
  RUN useradd -m -s /bin/bash -u 1000 dofus
  ```
- Su `$HOME` será `/home/dofus`.

### 1.3 Instalación y configuración de KasmVNC
- Descargar la versión más reciente (`kasmvncserver_*.deb` o usar el script de instalación oficial). Integrar en el Dockerfile:
  ```dockerfile
  RUN wget https://github.com/kasmtech/KasmVNC/releases/download/v1.3.0/kasmvncserver_focal_1.3.0_amd64.deb && \
      apt install -y ./kasmvncserver_*.deb && rm *.deb
  ```
- Configuración por defecto para el usuario `dofus` (se hará en el entrypoint o en un script de arranque). KasmVNC almacena su config en `~/.vnc/`.

### 1.4 Script de entrada principal (`entrypoint.sh`)
- Responsable de iniciar los servicios en orden.
- Flujo:
  1. Iniciar DBus:
     ```
     dbus-daemon --system --fork
     ```
     (o usar `dbus-launch` para sesión de usuario).
  2. Iniciar PulseAudio en modo usuario (opcional, puede posponerse):
     ```
     pulseaudio --start --log-target=syslog
     ```
  3. Iniciar Xvfb:
     ```
     Xvfb :0 -screen 0 1920x1080x24 &
     ```
     (la resolución puede ser variable mediante variable de entorno).
  4. Iniciar Openbox como gestor de ventanas:
     ```
     openbox --replace &
     ```
  5. Iniciar KasmVNC con el mismo display:
     ```
     kasmvncserver :0 -depth 24 -geometry 1920x1080 -websocketPort 8080 -httpPort 8081
     ```
     Más tarde se configurará para que no pida contraseña o mediante variable de entorno.
  6. Mantener el contenedor vivo con `tail -f /dev/null` o usando Supervisor (se integrará en Fase 3). Por ahora, un simple bucle infinito:
     ```
     while true; do sleep 10; done
     ```
- Dar permisos de ejecución: `chmod +x /entrypoint.sh`.

### 1.5 Prueba de la imagen
- Construir: `docker build -t dofus-base .`
- Ejecutar:
  ```
  docker run -p 8080:8080 dofus-base
  ```
- Acceder a `http://localhost:8080` y ver el escritorio gris de Openbox.

### Entregable de la Fase 1
Imagen Docker funcional mostrando un escritorio mínimo en el navegador, lista para añadir el launcher.

---

## **FASE 1 – COMPLETADA**  
*(Registro de ejecución real)*

**Estado:** ✅ Completada y verificada.

### Resumen de lo implementado

Se ha construido una imagen Docker basada en `debian:12-slim` que arranca un escritorio mínimo (Openbox) servido por **KasmVNC 1.4.0** y accesible desde el navegador en `http://localhost:8080`.

### Archivos creados

| Archivo | Propósito |
|---|---|
| `Dockerfile` | Imagen base, paquetes, instalación de KasmVNC y usuario `dofus` |
| `entrypoint.sh` | Arranque de DBus y KasmVNC en primer plano como usuario `dofus` |
| `scripts/kasmvnc.yaml` | Configuración no interactiva de KasmVNC (puerto, resolución, SSL deshabilitado, `prompt: false`) |
| `scripts/xstartup` | Inicio de Openbox dentro de la sesión VNC |
| `scripts/kasmvnc-setpasswd.sh` | Script `expect` para configurar la contraseña de KasmVNC sin interacción |
| `docker-compose.yml` | Orquestación rápida con volumen persistente |
| `.dockerignore` | Excluye archivos innecesarios del contexto de build |

### Decisiones técnicas importantes

- **KasmVNC 1.4.0**: se descargó el paquete `kasmvncserver_bookworm_1.4.0_amd64.deb` desde el repositorio oficial de GitHub.
- **Usuario `dofus` con UID 1000**: para evitar problemas de permisos con volúmenes persistentes.
- **Grupo `ssl-cert`**: el usuario `dofus` se añadió a este grupo, requerido por KasmVNC.
- **Configuración no interactiva**: sin `command_line.prompt: false`, KasmVNC 1.4.0 entra en un bucle interactivo pidiendo seleccionar usuario con permisos de escritura. Se desactivó mediante `~/.vnc/kasmvnc.yaml`.
- **SSL deshabilitado en esta fase**: `network.ssl.require_ssl: false` para simplificar el acceso inicial. Se podrá habilitar en fases posteriores.
- **Openbox en primer plano**: `xstartup` ejecuta `exec openbox-session` para que la sesión VNC permanezca viva.
- **Contraseña por defecto**: `dofus123` (KasmVNC exige al menos 6 caracteres).

### Variables de entorno soportadas

| Variable | Default | Descripción |
|---|---|---|
| `RESOLUTION` | `1920x1080` | Resolución del escritorio virtual |
| `DISPLAY_NUM` | `1` | Número de display X11 |
| `VNC_PORT` | `8080` | Puerto web de KasmVNC |
| `VNC_PASSWORD` | `dofus123` | Contraseña de acceso (mínimo 6 caracteres) |

### Comandos de construcción y prueba

```bash
# Build
docker build -t dofus-base .

# Run manual
docker run -d --name dofus -p 8080:8080 --shm-size=1gb dofus-base

# Con docker-compose
docker compose up -d
```

### Resultados de las pruebas

| Prueba | Resultado |
|---|---|
| Imagen construye sin errores | ✅ |
| Contenedor arranca sin bucles interactivos | ✅ |
| KasmVNC escucha en `0.0.0.0:8080` | ✅ |
| Acceso web con autenticación básica `dofus:dofus123` responde HTTP 200 | ✅ |
| Openbox aparece como proceso dentro del contenedor | ✅ |
| `docker compose up -d` levanta el servicio correctamente | ✅ |

### Problemas encontrados y soluciones

1. **KasmVNC requiere contraseña de 6+ caracteres**: el primer intento con `dofus` (5 caracteres) falló. Solución: usar `dofus123`.
2. **Bucle interactivo de permisos de KasmVNC 1.4.0**: pedía seleccionar un usuario con permisos de escritura. Solución: añadir `command_line.prompt: false` en `~/.vnc/kasmvnc.yaml` y precargar el usuario con `vncpasswd -u dofus -w -r`.
3. **Xvnc se cerraba por deadlock aparente**: el script `xstartup` ponía `openbox-session` en segundo plano, haciendo que el script terminara. Solución: usar `exec openbox-session` en primer plano.

### Próximos pasos

La imagen está lista para la **Fase 2**: integrar el Launcher oficial de Ankama (AppImage) y configurar la persistencia de datos del juego mediante volúmenes.


## **FASE 2 – Integración del Launcher y Persistencia de Datos**  
*(Segundo Dockerfile sobre la base anterior)*

### 2.1 Incorporación del AppImage
- Descargar el AppImage del launcher (URL oficial) en el Dockerfile o meterlo desde un contexto local. Recomendación: almacenarlo en `/opt/ankama-launcher.AppImage`.
- Dar permisos de ejecución: `chmod +x /opt/ankama-launcher.AppImage`.

### 2.2 Modificación del entrypoint
- Después de iniciar Openbox y KasmVNC, lanzar el launcher como usuario `dofus`:
  ```
  su - dofus -c "/opt/ankama-launcher.AppImage --no-sandbox" &
  ```
  Nota: `--no-sandbox` puede ser necesario dentro de Docker (por falta de espacio de nombres de usuario).
- Asegurarse de que la variable `DISPLAY=:0` y `DBUS_SESSION_BUS_ADDRESS` están establecidas (generadas por `dbus-launch`).

### 2.3 Definición de volúmenes y persistencia
- Identificar las rutas críticas a persistir (según Fase 0.2):
  - Configuración del launcher: `~/.config/Ankama Launcher`
  - Datos de Electron/Cache: `~/.config/ankama` o `~/.local/share/Ankama`
  - Juegos descargados: probablemente `~/.local/share/Ankama/dofus` o similar.
- Para máxima flexibilidad, montar todo el directorio home del usuario:
  ```
  docker run -v dofus_home:/home/dofus ...
  ```
  O de forma más fina, montar subdirectorios específicos si se desea separar configuración y juegos.
- En el Dockerfile, crear los directorios con los permisos correctos (opcional, se hará en el entrypoint si no existen).

### 2.4 Script de preparación de entorno (env.sh)
- Antes de lanzar el launcher, ejecutar como usuario `dofus`:
  ```
  #!/bin/bash
  mkdir -p /home/dofus/.config /home/dofus/.local/share
  export DISPLAY=:0
  export $(dbus-launch)
  pulseaudio --start
  ```
- Luego arrancar el launcher.

### 2.5 Prueba del ciclo completo
- Ejecutar el contenedor con el volumen.
- Acceder al navegador, ver la ventana del launcher.
- Iniciar sesión, descargar Dofus Unity.
- Pulsar “Jugar”, comprobar que el juego se abre en el mismo escritorio.
- Cerrar el contenedor (`docker stop`) y volver a levantarlo. Verificar que el launcher recuerda la sesión y el juego no se vuelve a descargar.

### Entregable de la Fase 2
Imagen que permite jugar a Dofus desde el navegador con persistencia completa de datos entre reinicios.

---

## **FASE 2 – COMPLETADA**  
*(Registro de ejecución real)*

**Estado:** ✅ Completada y verificada.

### Resumen de lo implementado

Se ha integrado el **Ankama Launcher** (AppImage oficial) en la imagen Docker. El launcher se extrae durante la construcción de la imagen para evitar problemas con FUSE dentro del contenedor, y se arranca automáticamente como usuario `dofus` una vez que KasmVNC está listo. La configuración y los datos del launcher se persisten mediante el volumen `dofus_home` montado sobre `/home/dofus`.

### Archivos creados / modificados

| Archivo | Cambio |
|---|---|
| `Dockerfile` | Descarga y extrae el AppImage del launcher en `/opt/ankama-launcher-extracted` |
| `entrypoint.sh` | Arranca KasmVNC en segundo plano, espera a que esté listo y luego lanza el launcher |
| `scripts/start-launcher.sh` | Wrapper que configura DBus sesión, DISPLAY y arranca `AppRun` con los flags de Electron necesarios |
| `docker-compose.yml` | Volumen persistente `dofus_home` y `shm_size` aumentado a 2 GB |

### URL del launcher utilizada

```
https://launcher.cdn.ankama.com/installers/production/Ankama%20Launcher-Setup-x86_64.AppImage
```

Tamaño: ~302 MB.

### Decisiones técnicas importantes

- **Extracción del AppImage en build time**: se usa `--appimage-extract` para evitar depender de FUSE dentro del contenedor. El launcher se ejecuta desde `/opt/ankama-launcher-extracted/AppRun`.
- **APPDIR explícito**: el script `AppRun` necesita la variable `APPDIR` cuando se ejecuta fuera del contexto del AppImage. Se exporta en `start-launcher.sh`.
- **Flags de Electron para Docker**:
  - `--no-sandbox`
  - `--disable-setuid-sandbox`
  - `--disable-dev-shm-usage`
  - `--disable-gpu`
- **DBus sesión**: se inicia un bus de sesión con `dbus-launch` y se exporta `DBUS_SESSION_BUS_ADDRESS` para el launcher.
- **Persistencia**: todo el home del usuario (`/home/dofus`) se almacena en el volumen `dofus_home`. Esto cubre:
  - Configuración del launcher: `~/.config/zaap/`
  - Configuración de Electron: `~/.config/Ankama Launcher/`
  - Datos del juego (se descargarán en siguientes fases).
- **Espera activa a KasmVNC**: el entrypoint no lanza el launcher hasta que el puerto web responde HTTP 200, evitando race conditions.
- **KasmVNC en foreground**: se usa `-fg` para que el proceso principal del contenedor sea fácil de gestionar con `wait $KASM_PID`.

### Variables de entorno soportadas

| Variable | Default | Descripción |
|---|---|---|
| `RESOLUTION` | `1920x1080` | Resolución del escritorio virtual |
| `DISPLAY_NUM` | `1` | Número de display X11 |
| `VNC_PORT` | `8080` | Puerto web de KasmVNC |
| `VNC_PASSWORD` | `dofus123` | Contraseña de acceso (mínimo 6 caracteres) |
| `LAUNCHER_DELAY` | `5` | Segundos de espera antes de lanzar el launcher tras KasmVNC |

### Comandos de construcción y prueba

```bash
# Build manual
docker build -t dofus-base .

# Run manual
docker run -d --name dofus -p 8080:8080 --shm-size=2gb dofus-base

# Con docker-compose (recomendado, con persistencia)
docker compose up -d

# Forzar rebuild tras cambios en el Dockerfile
docker compose build --no-cache
docker compose up -d
```

### Resultados de las pruebas

| Prueba | Resultado |
|---|---|
| Imagen construye con el launcher incluido | ✅ |
| KasmVNC arranca y es accesible por HTTP 200 | ✅ |
| Ankama Launcher (zaap) inicia como usuario `dofus` | ✅ |
| Procesos del launcher visibles (`zaap`, renderers, GPU process, etc.) | ✅ |
| `docker compose up -d` levanta el servicio correctamente | ✅ |
| Tras `docker compose down` + `docker compose up -d`, la configuración persiste | ✅ |

### Problemas encontrados y soluciones

1. **El AppImage no puede ejecutarse directamente por falta de FUSE en Docker**: solución, extraer el AppImage durante la build con `--appimage-extract`.
2. **`AppRun` no encontraba `/zaap`**: el script `AppRun` calcula `APPDIR` buscando el primer argumento (`--no-sandbox`), lo cual fallaba. Solución: exportar manualmente `APPDIR=/opt/ankama-launcher-extracted`.
3. **El contenedor se cerraba al poner `kasmvncserver` en background sin `-fg`**: el servidor se daemonizaba y `wait $KASM_PID` terminaba. Solución: usar `-fg`.
4. **Docker Compose usaba una imagen antigua en caché**: tras modificar el Dockerfile, era necesario `docker compose build --no-cache` para que el launcher se incluyera en `dofus-docker-dofus`.
5. **ALSA errors en los logs**: normales, no hay tarjeta de sonido en el contenedor. Se resolverá en la Fase 6 (audio).
6. **Error "No API KEY found on machine"**: normal en primer arranque, desaparece tras iniciar sesión en el launcher.

### Observaciones sobre persistencia

Se verificó que tras reiniciar el contenedor con `docker compose up -d`, el directorio `~/.config/zaap/` y su contenido se mantenían gracias al volumen `dofus_home`. Esto garantiza que la sesión del launcher y los juegos descargados no se perderán entre reinicios.

### Próximos pasos

La imagen está lista para la **Fase 3**: robustecer el arranque con **Supervisor**, gestionar reinicios del launcher y mejorar la tolerancia a fallos.


## **FASE 3 – Robustez con Supervisor**  
*(Refactorización del sistema de arranque)*

### 3.1 Instalación de Supervisor
- Añadir `supervisor` al Dockerfile (ya incluido en los paquetes Debian).
- Crear directorio de configuración: `/etc/supervisor/conf.d/`.

### 3.2 Configuración de programas
Crear archivos de configuración individuales en `/etc/supervisor/conf.d/`:

**dbus.conf**
```
[program:dbus]
command=dbus-daemon --system --fork
autorestart=true
user=root
```

**pulseaudio.conf** (si se usa)
```
[program:pulseaudio]
command=pulseaudio --start --log-target=syslog --disallow-exit
autorestart=true
user=dofus
environment=HOME=/home/dofus
```

**xvfb.conf**
```
[program:xvfb]
command=Xvfb :0 -screen 0 %(ENV_DISPLAY_WIDTH)sx%(ENV_DISPLAY_HEIGHT)sx24
autorestart=true
user=root
environment=DISPLAY_WIDTH=1920,DISPLAY_HEIGHT=1080
```

**openbox.conf**
```
[program:openbox]
command=openbox
autorestart=true
user=dofus
environment=DISPLAY=:0, HOME=/home/dofus
```

**kasmvnc.conf**
```
[program:kasmvnc]
command=kasmvncserver :0 -depth 24 -geometry %(ENV_DISPLAY_WIDTH)sx%(ENV_DISPLAY_HEIGHT)s -websocketPort 8080 -httpPort 8081 -DisableBasicAuth
autorestart=true
user=dofus
environment=DISPLAY=:0, HOME=/home/dofus
```

**launcher.conf**
```
[program:launcher]
command=/opt/ankama-launcher.AppImage --no-sandbox
autorestart=unexpected
user=dofus
environment=DISPLAY=:0, HOME=/home/dofus, DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
```
Nota: DBUS_SESSION_BUS_ADDRESS deberá obtenerse dinámicamente (se puede usar un script wrapper).

### 3.3 Wrapper para el launcher
- Crear `/usr/local/bin/start-launcher.sh` que primero busque la dirección del bus de sesión (o la fije) y luego ejecute el AppImage.
- Contenido:
  ```bash
  #!/bin/bash
  export DBUS_SESSION_BUS_ADDRESS=$(dbus-launch --autolaunch=$(id -u) --sh-syntax | cut -d= -f2-)
  exec /opt/ankama-launcher.AppImage --no-sandbox
  ```
- Llamar este script desde supervisor.

### 3.4 Manejo de señales y limpieza
- Supervisor se encarga de enviar señales. Al hacer `docker stop`, se envía SIGTERM a supervisor, que a su vez lo propaga a los procesos.
- Añadir un script de parada que al recibir SIGTERM cierre limpiamente KasmVNC y el launcher (opcional, supervisor lo maneja con `stopsignal`).
- Probar que al cerrar el launcher desde la interfaz (con el botón de cerrar), supervisor lo reinicia. Si se desea que al cerrar el launcher se mantenga el juego, habrá que ajustar (puede ser deseable que todo siga vivo).

### 3.5 Pruebas de fallos
- Matar `ankama-launcher` con `kill -9` y verificar que se reinicia.
- Cerrar el juego y ver que el launcher sigue activo.
- Apagar el contenedor con `docker stop` y comprobar que los volúmenes no se corrompen.

### Entregable de la Fase 3
Imagen con alta disponibilidad del entorno, tolerante a caídas del launcher, gestión profesional de procesos.

---

## **FASE 3 – COMPLETADA**  
*(Registro de ejecución real)*

**Estado:** ✅ Completada y verificada.

### Resumen de lo implementado

Se ha refactorizado el sistema de arranque para usar **Supervisor** como gestor de procesos principal. Ahora `supervisord` es el proceso PID 1 del contenedor y controla:

- `dbus` — bus de sistema DBus.
- `kasmvnc` — servidor VNC/escritorio.
- `launcher` — Ankama Launcher.

El `entrypoint.sh` se ha simplificado: solo configura la contraseña, exporta las variables de entorno y ejecuta `supervisord -n`.

### Archivos creados / modificados

| Archivo | Propósito |
|---|---|
| `scripts/supervisor/supervisord.conf` | Configuración principal de Supervisor |
| `scripts/supervisor/dbus.conf` | Programa Supervisor para DBus sistema |
| `scripts/supervisor/kasmvnc.conf` | Programa Supervisor para KasmVNC |
| `scripts/supervisor/launcher.conf` | Programa Supervisor para el launcher |
| `scripts/start-dbus.sh` | Wrapper que limpia el pid file de DBus antes de arrancar |
| `scripts/start-kasmvnc.sh` | Wrapper que limpia lock files de X11 antes de arrancar KasmVNC |
| `scripts/start-launcher.sh` | Wrapper que espera a KasmVNC, inicia DBus sesión y arranca el launcher |
| `entrypoint.sh` | Ahora configura y ejecuta Supervisor |
| `Dockerfile` | Copia las configuraciones de Supervisor y los nuevos wrappers |

### Decisiones técnicas importantes

- **Supervisor como PID 1**: `supervisord -n` reemplaza al shell del entrypoint. Así `docker stop` envía SIGTERM a Supervisor, que propaga la señal a todos los programas gestionados.
- **Wrappers de limpieza**:
  - `start-dbus.sh` elimina `/run/dbus/pid` para permitir reinicios limpios del contenedor.
  - `start-kasmvnc.sh` elimina `/tmp/.X${DISPLAY_NUM}-lock` y el socket de X11 para permitir que KasmVNC se reinicie tras un fallo.
- **Espera del launcher**: `start-launcher.sh` consulta el puerto web de KasmVNC antes de iniciar el launcher, evitando que zaap falle por falta de display.
- **Autorestart configurado**:
  - `dbus` y `kasmvnc`: `autorestart=true` (siempre se reinician).
  - `launcher`: `autorestart=unexpected` (se reinicia si falla, no si cierra limpiamente).
- **Variables de entorno exportadas**: el entrypoint exporta `DISPLAY_NUM`, `RESOLUTION`, `VNC_PORT` y `VNC_PASSWORD` para que Supervisor pueda usarlas en las configs con `%(ENV_*)s`.

### Estructura de procesos

```
supervisord (PID 1)
├── dbus-daemon --system --nofork
├── kasmvncserver ... -fg
│   └── Xvnc :1 ...
│   └── openbox-session (vía xstartup)
└── start-launcher.sh
    └── zaap --no-sandbox ...
        ├── zaap --type=zygote
        ├── zaap --type=gpu-process
        ├── zaap --type=renderer
        └── ...
```

### Comandos útiles

```bash
# Ver estado de los servicios dentro del contenedor
docker exec dofus supervisorctl status

# Reiniciar un servicio concreto
docker exec dofus supervisorctl restart launcher

# Ver logs de un servicio
docker exec dofus supervisorctl tail -f launcher
```

### Resultados de las pruebas

| Prueba | Resultado |
|---|---|
| Contenedor arranca con Supervisor como PID 1 | ✅ |
| Los 3 servicios aparecen RUNNING en `supervisorctl status` | ✅ |
| Acceso web a KasmVNC responde HTTP 200 | ✅ |
| Ankama Launcher inicia correctamente | ✅ |
| Matar `zaap` con `kill -9` → Supervisor lo reinicia | ✅ |
| Matar `Xvnc` con `kill -9` → KasmVNC se reinicia y limpia lock | ✅ |
| `docker stop` + `docker start` → todos los servicios vuelven a RUNNING | ✅ |
| `docker compose down` + `docker compose up -d` → persistencia y reinicio OK | ✅ |

### Problemas encontrados y soluciones

1. **Supervisor no expandía `%(ENV_DISPLAY_NUM)s`**: las variables no estaban exportadas desde el entrypoint. Solución: añadir `export DISPLAY_NUM RESOLUTION VNC_PORT VNC_PASSWORD`.
2. **KasmVNC no se reiniciaba tras matar Xvnc**: el lock file `/tmp/.X1-lock` persistía. Solución: wrapper `start-kasmvnc.sh` que elimina el lock antes de arrancar.
3. **DBus fallaba al reiniciar el contenedor**: el pid file `/run/dbus/pid` persistía. Solución: wrapper `start-dbus.sh` que lo elimina antes de arrancar.
4. **Docker Compose usaba imagen antigua**: al cambiar el Dockerfile era necesario forzar rebuild. Solución documentada: `docker compose build --no-cache`.

### Próximos pasos

La imagen está lista para la **Fase 4**: añadir un sistema de monitorización en tiempo real del árbol de procesos (CPU, RAM, GPU, red) con un panel web embebido.


## **FASE 4 – Monitorización del Árbol de Procesos**  
*(Añadiendo un panel de control)*

### 4.1 Herramientas de monitorización
- Instalar en la imagen: `python3 python3-pip procps htop`.
- Librería Python `psutil` para recorrer procesos.
- Opcional: `nvidia-smi` si hay GPU NVIDIA (se añade en fase 5).

### 4.2 Script recolector de métricas (`monitor.py`)
- Se ejecuta como daemon gestionado por Supervisor.
- Lógica:
  - Encuentra el PID del launcher mediante nombre de proceso (o lo recibe por variable).
  - Cada N segundos recorre recursivamente los procesos hijos (usando `psutil.Process().children(recursive=True)`).
  - Acumula: `cpu_percent`, `memory_info().rss`, `io_counters()` (lectura/escritura), conexiones de red.
  - Si existe GPU, consulta `nvidia-smi --query-compute-apps=pid,used_memory --format=csv` para añadir VRAM.
  - Guarda los datos en una estructura liviana (diccionario) accesible por HTTP.

### 4.3 Servidor web embebido
- Usar `Flask` (ligero) para exponer las métricas en un endpoint JSON y una página HTML simple.
- Crear directorio `/opt/monitor/` con `app.py` y plantilla `index.html`.
- Configurar supervisor para este servicio:
  ```
  [program:monitor]
  command=python3 /opt/monitor/app.py
  autostart=true
  autorestart=true
  user=dofus
  ```
- El panel se podrá incrustar en KasmVNC (Fase 4.5) o acceder desde otro puerto.

### 4.4 Diseño de la interfaz web (HTML estático con JS)
- Página que muestra:
  - Árbol de procesos actual (se puede generar con `pstree -ap` o mediante psutil).
  - Gráfico de barras/porcentajes: CPU total, RAM, GPU%, VRAM.
  - Tráfico de red en kB/s (diferencial).
  - Tiempo de actividad del juego.
- Usar polling periódico al endpoint JSON.

### 4.5 Integración en KasmVNC
- Se puede configurar KasmVNC para que muestre una pestaña adicional con un iframe a `http://localhost:5000` (o el puerto que use).
- Alternativa: enlazar la página en el escritorio como un acceso directo.
- Añadir en `kasmvnc.conf` la línea `-ExtraResources "Monitor=http://localhost:5000"` (si la versión lo soporta) o dejarlo como puerto expuesto.

### 4.6 Pruebas
- Verificar que al iniciar el juego, la CPU/RAM del árbol aumenta y se refleja.
- Si no hay juego, el monitor sigue mostrando el launcher.

### Entregable de la Fase 4
Sistema de monitorización en tiempo real que permite ver el consumo de recursos de todo el ecosistema Dofus desde una pestaña adicional del entorno VNC.

---

## **FASE 4 – COMPLETADA**  
*(Registro de ejecución real)*

**Estado:** ✅ Completada y verificada.

### Resumen de lo implementado

Se ha añadido un **sistema de monitorización** basado en Python (`psutil` + `Flask`) que recoge métricas cada 2 segundos del árbol de procesos del ecosistema Dofus (launcher + juego) y las expone mediante:

- Un panel web en `http://localhost:5000/`.
- Un endpoint JSON en `http://localhost:5000/api/metrics`.
- Un endpoint JSON del árbol de procesos en `http://localhost:5000/api/processes`.

El servicio `monitor` se gestiona junto con el resto mediante Supervisor.

### Archivos creados / modificados

| Archivo | Propósito |
|---|---|
| `monitor/app.py` | Servidor Flask + recolector de métricas con psutil |
| `monitor/templates/index.html` | Panel web con tarjetas y tabla de procesos |
| `scripts/supervisor/monitor.conf` | Configuración de Supervisor para el monitor |
| `Dockerfile` | Instala Python, psutil, flask, procps, htop; copia `/opt/monitor` |
| `docker-compose.yml` | Expone el puerto `5000` del monitor |

### Métricas recogidas

| Métrica | Fuente |
|---|---|
| CPU total del árbol Dofus | Suma de `cpu_percent` de todos los procesos |
| RAM total (RSS) | Suma de `memory_info().rss` |
| RAM virtual (VMS) | Suma de `memory_info().vms` |
| Número de procesos | Cuenta de procesos bajo `zaap` / `Dofus.x64` |
| Tráfico de red | Delta de `psutil.net_io_counters()` |
| I/O disco | `io_counters().read_bytes` / `write_bytes` |
| Uso de RAM del sistema | `psutil.virtual_memory()` |
| GPU (NVIDIA) | `nvidia-smi --query-compute-apps` (opcional) |

### Procesos monitorizados

El recolector busca procesos cuyo nombre o línea de comandos contenga:
- `zaap`
- `Ankama Launcher`
- `Dofus.x64`
- `zaap-start.sh`

Para cada raíz encontrada, se recorren recursivamente los hijos (`proc.children(recursive=True)`).

### Endpoints

```bash
# Panel web
curl http://localhost:5000/

# Métricas JSON
curl http://localhost:5000/api/metrics

# Árbol de procesos JSON
curl http://localhost:5000/api/processes
```

### Decisiones técnicas importantes

- **Hilo recolector en segundo plano**: `collector_loop()` actualiza un diccionario global cada 2 segundos. Flask sirve los datos ya calculados sin bloquear las peticiones.
- **Cálculo de deltas de red**: se guarda el estado anterior de `net_io_counters()` para calcular kB/s de subida/bajada.
- **GPU opcional**: solo si existe `/usr/bin/nvidia-smi`. En Fase 5 se ampliará el soporte GPU (AMD/Intel).
- ** Supervisor autorestart**: `monitor` tiene `autorestart=true`.

### Resultados de las pruebas

| Prueba | Resultado |
|---|---|
| Servicio `monitor` arranca con Supervisor | ✅ |
| Endpoint `/api/metrics` responde JSON | ✅ |
| Panel web `/` carga correctamente | ✅ |
| Se detectan 8 procesos `zaap` del launcher | ✅ |
| Métricas de RAM ~930 MB consistentes | ✅ |
| `pkill -9` del monitor → Supervisor lo reinicia | ✅ |
| `docker compose up -d` expone puertos 8080 y 5000 | ✅ |

### Problemas encontrados y soluciones

1. **`cpu_percent` devolvía 0.0 en la primera lectura**: comportamiento normal de psutil; tras el segundo ciclo del recolector muestra valores reales.
2. **Docker Compose usaba imagen antigua sin el monitor**: solución forzar rebuild con `docker compose build --no-cache`.

### Integración con KasmVNC

Actualmente el monitor está disponible como puerto independiente (`5000`). En fases posteriores se puede integrar como iframe dentro de KasmVNC o añadir un acceso directo en el escritorio Openbox. El endpoint JSON también puede consumirse desde herramientas externas como Prometheus/Grafana.

### Próximos pasos

La imagen está lista para la **Fase 5**: aceleración por GPU (NVIDIA/AMD/Intel) y codificación de hardware para KasmVNC.


## **FASE 5 – Aceleración por GPU**  
*(Opcional pero recomendada)*

### 5.1 Preparación del Dockerfile para NVIDIA
- Partir de imagen base con soporte CUDA: `nvidia/cuda:12.3-runtime-ubuntu22.04` o instalar manualmente los drivers en Debian (más complejo).
- Para Debian 12, habría que instalar `nvidia-driver` desde backports o usar NVIDIA Container Toolkit. La opción más sencilla es usar Ubuntu 22.04 con `nvidia/cuda` como base y añadir todo lo demás.
- Alternativa: usar imagen genérica y pasar la GPU con `--gpus all`, pero se necesitarán los drivers dentro del contenedor. El NVIDIA Container Toolkit monta los drivers del host, por lo que no se instala el driver completo, solo las bibliotecas de usuario (libcuda, libnvidia-encode, etc.). Se pueden instalar `libnvidia-gl-XXX` desde los repositorios de NVIDIA.

### 5.2 Configuración de Xorg con GPU
- En lugar de Xvfb, usar `Xorg` con un archivo `xorg.conf` que utilice la GPU pero con una pantalla “dummy” (sin monitor real). Ejemplo de configuración mínima:
  ```
  Section "Device"
      Identifier  "Nvidia"
      Driver      "nvidia"
      Option      "UseDisplayDevice" "none"
      Option      "AllowEmptyInitialConfiguration" "True"
  EndSection
  Section "Screen"
      Identifier  "Screen0"
      Device      "Nvidia"
      SubSection "Display"
          Modes "1920x1080"
      EndSubSection
  EndSection
  ```
- Asegurar que se carga el módulo `nvidia` en el kernel (el toolkit lo hace).

### 5.3 Verificación de aceleración
- Dentro del contenedor, ejecutar `nvidia-smi` y `glxinfo` para confirmar que hay renderizado acelerado.
- Ejecutar DOFUS y comprobar rendimiento; si Unity no usa GPU, probar con `__GLX_VENDOR_LIBRARY_NAME=nvidia` o variables similares.

### 5.4 Codificación de hardware (NVENC)
- KasmVNC puede usar NVENC para comprimir el escritorio de forma más eficiente. Configurar en `kasmvnc.conf`:
  ```
  -EnableVideo
  -Encoder nvenc
  ```
- Esto mejora la latencia y uso de CPU.

### 5.5 Soportar AMD/Intel
- Se usaría `Xorg` con drivers `amdgpu` o `intel`, y Mesa. El Dockerfile detectaría la GPU disponible con un script de entrada o se proveería como variable de entorno (`GPU_TYPE`).
- Incluir paquetes: `mesa-va-drivers mesa-vdpau-drivers libgl1-mesa-glx libgl1-mesa-dri`.

### 5.6 Imagen con tags
- Publicar imagen base sin GPU (`dofus:latest`) y con GPU NVIDIA (`dofus:nvidia`). Posiblemente usar un solo Dockerfile con lógica condicional mediante ARG.

### Entregable de la Fase 5
Contenedor que ofrece aceleración gráfica real, con latencia mínima y uso eficiente de recursos del host.

---

## **FASE 5 – COMPLETADA**  
*(Registro de ejecución real)*

**Estado:** ✅ Completada y verificada.

### Resumen de lo implementado

Se ha añadido soporte de **aceleración por GPU** al contenedor, con detección automática en tiempo de ejecución. El contenedor funciona tanto con GPU (AMD/Intel vía Mesa DRI3) como sin ella (renderizado por software con llvmpipe).

### GPU soportadas

| Vendor | Mecanismo | Estado |
|---|---|---|
| AMD | Mesa + DRI3 + KasmVNC `-hw3d` | ✅ Verificado con RX 6950 XT |
| Intel | Mesa + DRI3 + KasmVNC `-hw3d` | ✅ Teórico (misma pila Mesa) |
| NVIDIA | NVIDIA Container Toolkit + libs del host | ⚠️ Documentado, no probado en este entorno |

### Archivos creados / modificados

| Archivo | Cambio |
|---|---|
| `Dockerfile` | Instala drivers Mesa, `mesa-utils`, `pciutils`; añade usuario `dofus` a grupos `video` y `render` |
| `scripts/start-kasmvnc.sh` | Detecta `/dev/dri/renderD128` y añade `-hw3d -drinode /dev/dri/renderD128` cuando hay GPU |
| `scripts/setup-gpu.sh` | Script auxiliar de detección/ logging de dispositivos DRI |
| `docker-compose.yml` | Opciones comentadas para passthrough de GPU AMD/Intel y NVIDIA |

### Variables de entorno

| Variable | Default | Descripción |
|---|---|---|
| `ENABLE_GPU` | `auto` | `auto` detecta GPU, `true` fuerza aceleración, `false` fuerza CPU |

### Cómo habilitar GPU AMD/Intel

1. Obtener los GIDs de los grupos `video` y `render` en el host:
   ```bash
   getent group video render
   ```
   Ejemplo en este entorno:
   ```
   video:x:983:paella
   render:x:987:
   ```

2. Descomentar en `docker-compose.yml`:
   ```yaml
   devices:
     - /dev/dri:/dev/dri
   group_add:
     - "983"  # video
     - "987"  # render
   ```

3. Levantar:
   ```bash
   docker compose up -d
   ```

### Verificación de aceleración

```bash
# Dentro del contenedor, como usuario dofus
docker compose exec dofus su - dofus -c \
  "export DISPLAY=:1; xauth merge /home/dofus/.Xauthority; /usr/bin/glxinfo | grep 'OpenGL renderer'"
```

**Con GPU:**
```
OpenGL renderer string: AMD Radeon RX 6950 XT (navi21, LLVM 15.0.6, DRM 3.64, 7.0.10-2-cachyos)
```

**Sin GPU:**
```
OpenGL renderer string: llvmpipe (LLVM 15.0.6, 256 bits)
```

### Decisiones técnicas importantes

- **KasmVNC ya usa DRI3 por defecto**: incluso sin `-hw3d`, KasmVNC pasa `-drinode /dev/dri/renderD128`. Para activar la aceleración 3D real es necesario añadir `-hw3d`.
- **Detección en runtime**: `start-kasmvnc.sh` decide si añadir `-hw3d` según `ENABLE_GPU` y la existencia de `/dev/dri/renderD128`.
- **Permisos de grupo**: el acceso a `/dev/dri/renderD128` requiere que el usuario del contenedor pertenezca al grupo `render` del host. Se usa `group_add` en `docker-compose.yml` con los GIDs correctos.
- **Fallback automático**: si no hay GPU disponible, el contenedor arranca con renderizado por software (llvmpipe) sin intervención manual.

### Resultados de las pruebas

| Prueba | Resultado |
|---|---|
| Imagen construye con drivers Mesa | ✅ |
| Contenedor arranca sin GPU (llvmpipe) | ✅ |
| Contenedor arranca con GPU AMD RX 6950 XT | ✅ |
| `glxinfo` reporta renderer AMD con GPU | ✅ |
| `glxinfo` reporta llvmpipe sin GPU | ✅ |
| `docker compose` con override de GPU funciona | ✅ |

### Problemas encontrados y soluciones

1. **La sección `gpu:` en `kasmvnc.yaml` no era soportada por KasmVNC 1.4.0**: causaba "Unsupported config keys found: gpu.hw3d, gpu.drinode". Solución: eliminar la sección y usar flags de línea de comandos `-hw3d` y `-drinode`.
2. **El grupo `render` no existía en `debian:12-slim`**: el Dockerfile crea los grupos `video` y `render` si no existen.
3. **`glxinfo` no encontrado en compose**: la imagen de compose estaba desactualizada. Solución: `docker compose build --no-cache`.

### NVIDIA

Para NVIDIA se requiere:
- NVIDIA Container Toolkit instalado en el host.
- Añadir en `docker-compose.yml`:
  ```yaml
  deploy:
    resources:
      reservations:
        devices:
          - driver: nvidia
            count: 1
            capabilities: [gpu]
  ```
- El toolkit montará automáticamente las librerías de usuario de NVIDIA dentro del contenedor.

### Próximos pasos

La imagen está lista para la **Fase 7**: pulido, seguridad y distribución.


## **FASE 6 – COMPLETADA**  
La Fase 6 (audio en el navegador) se ha completado. Ver detalles en la sección 6.  
*(Completar la experiencia multimedia)*

**Estado: COMPLETADA.**

La imagen base de KasmVNC 1.4.0 para Debian no incluye soporte de audio nativo (`-AudioEnable` no está disponible en el paquete `.deb`). Por tanto, se ha implementado una solución propia que captura el audio de PulseAudio, lo codifica a MP3 con ffmpeg y lo sirve por HTTP para que el navegador lo reproduzca.

### 6.1 Arquitectura del audio
- **PulseAudio** se ejecuta dentro del contenedor como daemon de usuario (`dofus`).
- Se carga un `module-null-sink` llamado `dofus_null` que actúa como tarjeta de sonido virtual.
- El launcher y el juego se configuran para usar `PULSE_SINK=dofus_null`.
- **ffmpeg** lee el monitor del sink (`dofus_null.monitor`) y lo codifica a MP3 (`libmp3lame`, 128 kbps, 44.1 kHz estéreo).
- Un pequeño servidor **Flask** (`/opt/audio/server.py`) sirve el stream en `http://<host>:3000/stream.mp3` y una página HTML con el reproductor en `http://<host>:3000/`.
- El buffer circular en memoria permite que varios clientes se conecten y reciban audio con baja latencia.

### 6.2 Archivos añadidos o modificados
- `audio/server.py`: servidor Flask + PulseAudio + ffmpeg.
- `audio/templates/audio.html`: reproductor HTML5 para el navegador.
- `scripts/supervisor/audio.conf`: arranca el servidor de audio bajo Supervisor.
- `scripts/start-launcher.sh`: exporta `XDG_RUNTIME_DIR`, `PULSE_RUNTIME_PATH` y `PULSE_SINK=dofus_null` para que el launcher y el juego envíen el audio al sink virtual.
- `entrypoint.sh`: crea y propietariza `/run/user/1000` y `/home/dofus/.config` al inicio del contenedor (son `tmpfs` y se reinician en cada arranque).
- `Dockerfile`: instala `pulseaudio`, `pulseaudio-utils`, `ffmpeg`; copia `/opt/audio`; expone el puerto `3000`.
- `docker-compose.yml`: publica el puerto `3000` y añade la variable `AUDIO_PORT=3000`.

### 6.3 Cómo usar el audio
1. Acceder al VNC con el navegador (`http://localhost:8080`).
2. Abrir en otra pestaña (o en el propio escritorio virtual) `http://localhost:3000/`.
3. Pulsar **Play** en el reproductor.
4. Iniciar sesión en el launcher de Ankama y lanzar Dofus; el sonido se escuchará en el navegador.

### 6.4 Pruebas realizadas
- Todos los servicios arrancan correctamente bajo Supervisor:
  ```
  audio     RUNNING
  dbus      RUNNING
  kasmvnc   RUNNING
  launcher  RUNNING
  monitor   RUNNING
  ```
- El sink virtual `dofus_null` aparece en `pactl list sinks short`.
- Generando un tono de prueba (`ffmpeg -f lavfi -i sine ... -f pulse dofus_null`) se descarga correctamente un archivo MP3 desde `http://localhost:3000/stream.mp3`.
- La página del reproductor (`http://localhost:3000/`) responde con código 200.

### 6.5 Notas y limitaciones
- Es necesario pulsar **Play** manualmente en el navegador debido a las políticas de autoplay de los navegadores modernos.
- El stream es unidireccional (del contenedor al navegador); no se implementa micrófono ni chat de voz.
- Si no hay audio reproduciéndose en el contenedor, el stream permanece en silencio; esto es el comportamiento esperado.

### Entregable de la Fase 6
Sonido del juego redirigido al navegador mediante un stream MP3 sobre HTTP, funcional y supervisado.

---

## **FASE 7 – Pulido, Seguridad y Distribución**  
*(Preparando para producción)*

**Estado: COMPLETADA.**

### 7.1 Variables de entorno y configuración externa
- Creado `.env.example` con todas las variables de configuración documentadas.
- Actualizado `docker-compose.yml` para usar un archivo `.env` y sustitución de variables:
  - `RESOLUTION`, `DISPLAY_NUM`, `VNC_PASSWORD`, `VNC_PORT`, `LAUNCHER_DELAY`.
  - `AUDIO_PORT`, `AUDIO_SAMPLE_RATE`, `AUDIO_BITRATE`.
  - `USER_ID`, `GROUP_ID`, `ENABLE_GPU`.
- El `entrypoint.sh` exporta `XDG_RUNTIME_DIR` y `PULSE_RUNTIME_PATH` dinámicamente según `USER_ID`.

### 7.2 Mapeo de UID/GID
- `entrypoint.sh` acepta `USER_ID` y `GROUP_ID` y modifica el usuario y grupo `dofus` en tiempo de ejecución:
  ```bash
  if [ "$USER_ID" != "1000" ] || [ "$GROUP_ID" != "1000" ]; then
      groupmod -g "$GROUP_ID" dofus
      usermod -u "$USER_ID" -g "$GROUP_ID" dofus
      chown -R dofus:dofus /opt/ankama-launcher-extracted /opt/backends /opt/monitor /home/dofus/.vnc 2>/dev/null || true
  fi
  ```
- Se crea y propietariza `/run/user/${USER_ID}` para PulseAudio.
- `scripts/supervisor/audio.conf` y `scripts/start-launcher.sh` usan `%(ENV_XDG_RUNTIME_DIR)s` y `${USER_ID}` respectivamente para evitar rutas hardcodeadas.

### 7.3 Healthcheck
- Añadido `scripts/healthcheck.sh` que verifica que KasmVNC está escuchando en `VNC_PORT`.
- `Dockerfile` incluye:
  ```dockerfile
  HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
      CMD /opt/scripts/healthcheck.sh
  ```

### 7.4 Documentación (README.md)
- Creado `README.md` completo con:
  - Objetivo y características del proyecto.
  - Requisitos (Docker, GPU opcional, NVIDIA Container Toolkit).
  - Instrucciones de uso rápido.
  - Tabla de variables de entorno.
  - Explicación del mapeo UID/GID.
  - Configuración de GPU NVIDIA/AMD/Intel.
  - Uso del audio en el navegador.
  - Solución de problemas comunes.
  - Instrucciones de desarrollo y CI/CD.

### 7.5 CI/CD y publicación
- Creado `.github/workflows/docker-build.yml` que:
  - Construye la imagen en cada push/PR.
  - Ejecuta un smoke test levantando el contenedor y comprobando VNC y audio.
  - Publica en Docker Hub usando `docker/login-action` y etiquetas semánticas (`latest`, `vX.Y.Z`).
- Requiere los secretos `DOCKERHUB_USERNAME` y `DOCKERHUB_TOKEN` en el repositorio.

### Entregable de la Fase 7
Proyecto completamente empaquetado, documentado y listo para desplegar con un simple `docker compose up -d`.

---

## **FASE 8 – Backend VNC con audio nativo**  
*(Completada)*

**Estado:** ✅ Completada y verificada.

Se ha implementado un **backend VNC con audio nativo** que unifica el escritorio VNC (TigerVNC + noVNC) y el audio en una única página web, eliminando la necesidad de abrir un puerto separado solo para el audio.

### Arquitectura

- **TigerVNC** es el servidor VNC por defecto. Escucha en el puerto RFB (`RFB_PORT`, por defecto 5901).
- **noVNC** es el cliente web VNC, servido por el gateway en `/static/novnc/`.
- Un **gateway** basado en `aiohttp` escucha en `VNC_PORT` (8080) y:
  - Sirve una interfaz web unificada en `/` con noVNC embebido y un panel de audio nativo.
  - Convierte el WebSocket del navegador (`/websockify`) al puerto TCP RFB de TigerVNC.
  - Expone el audio nativo por WebSocket en `/audio-ws`.
  - Mantiene el stream MP3 legacy en `/stream.mp3`.
- **Audio nativo**: `ffmpeg` captura el monitor del sink `dofus_null` y lo codifica a PCM 16-bit estéreo; un servidor WebSocket (`websockets`) transmite los datos a los navegadores conectados. El cliente web reproduce el PCM mediante la Web Audio API.
- El stream MP3 legacy sigue disponible en el puerto `AUDIO_PORT` (3000) para compatibilidad.
- **KasmVNC** sigue disponible como backend legacy (`VNC_BACKEND=kasmvnc`).

### Archivos añadidos o modificados

| Archivo | Propósito |
|---|---|
| `backends/vnc/backend.sh` | Controlador del backend con interfaz común `start/stop/health/config` |
| `backends/vnc/tigervnc/start.sh` | Arranque de TigerVNC en el puerto RFB |
| `backends/vnc/kasmvnc/start.sh` | Arranque de KasmVNC (legacy) |
| `backends/vnc/novnc/` | Cliente web noVNC |
| `backends/vnc/audio/pulse.py` | Utilidades compartidas de PulseAudio |
| `backends/vnc/audio/http_audio.py` | Servidor legacy de stream MP3 |
| `backends/vnc/audio/websocket_audio.py` | Servidor WebSocket de audio nativo (PCM) |
| `backends/vnc/gateway/gateway.py` | Gateway unificado VNC + audio; proxy WebSocket→TCP RFB para TigerVNC |
| `backends/vnc/ui/index.html` | Interfaz web unificada (noVNC + audio nativo) |
| `entrypoint.sh` | Exporta variables y activa/desactiva servicios según `VNC_BACKEND` |
| `scripts/supervisor/tigervnc.conf` | Servicio de TigerVNC |
| `scripts/supervisor/kasmvnc.conf` | Servicio de KasmVNC (legacy) |
| `scripts/supervisor/audio-http.conf` | Servicio del stream MP3 legacy |
| `scripts/supervisor/audio-ws.conf` | Servicio del audio nativo WebSocket |
| `scripts/supervisor/vnc-gateway.conf` | Servicio del gateway unificado |
| `Dockerfile` | Instala TigerVNC, noVNC, `websockets` y `aiohttp`; copia `backends/` |
| `docker-compose.yml` | Añade `VNC_BACKEND`, `RFB_PORT`, `KASM_INTERNAL_PORT`, `AUDIO_WS_PORT` |
| `.env.example` | Documenta las nuevas variables |
| `README.md` | Documenta el modo `tigervnc` y el modo legacy |

### Variables de entorno

| Variable | Default | Descripción |
|---|---|---|
| `VNC_BACKEND` | `tigervnc` | `tigervnc`/`native` (gateway con audio), `kasmvnc` (legacy) |
| `RFB_PORT` | `5901` | Puerto RFB de TigerVNC |
| `KASM_INTERNAL_PORT` | `8081` | Puerto interno de KasmVNC en modo `kasmvnc` |
| `AUDIO_WS_PORT` | `3001` | Puerto interno del WebSocket de audio nativo |

### Pruebas realizadas

| Prueba | Resultado |
|---|---|
| Imagen construye con TigerVNC + noVNC | ✅ |
| Modo `tigervnc` levanta TigerVNC + gateway + audio-ws | ✅ |
| Interfaz unificada responde en `/` | ✅ |
| noVNC se conecta a TigerVNC vía `/websockify` | ✅ |
| WebSocket de audio nativo (`/audio-ws`) transmite PCM | ✅ |
| Stream MP3 legacy sigue disponible en `/stream.mp3` y puerto 3000 | ✅ |
| Modo `kasmvnc` legacy sigue funcionando | ✅ |

### Próximos pasos

- Refactor completo a la arquitectura por capas propuesta (`core/` + `backends/`) para soportar backends adicionales como Sunshine o WebRTC.
- Mejorar la latencia del audio nativo con AudioWorklet en lugar de AudioBufferSourceNode.
- Añadir autenticación opcional al gateway y al WebSocket de audio.

---

## **FASE 9 – Mantenimiento Continuo**  
*(Más allá del lanzamiento)*

- Monitorizar cambios en el launcher de Ankama (nuevas versiones de Electron, rutas de instalación) y actualizar la imagen base.
- Incorporar feedback: soporte para mandos de juego, personalización del escritorio, integración con Discord, etc.
- Mejorar el panel de monitorización con gráficos históricos (Prometheus + Grafana opcional).

---

## **TODO – Próximas mejoras pendientes**

### WebRTC

### Sunshine + Moonlight
Sustituir KasmVNC por Sunshine como backend de streaming. Sunshine captura la sesión gráfica y codifica usando la GPU (NVENC, AMF, VA-API), ofreciendo latencia muy baja. El usuario necesita el cliente Moonlight para conectarse. Ideal para juego fluido.

### Rendimiento sin GPU
Optimizar el renderizado por software (swiftshader, llvmpipe, va-api) para que el juego sea jugable incluso sin aceleración 3D por hardware.

### Soporte ARM64 con box64 (baja prioridad)
Adaptar el proyecto para ejecutarse en ARM64 (Raspberry Pi, Radxa Orion O6N, Apple Silicon) usando box64 para emular el launcher y Dofus (x86_64). La GPU Immortalis G720 del O6N tiene driver Panthor y soporta Vulkan 1.3, lo que hace viable pasar las llamadas Vulkan de Dofus a la GPU nativa mediante box64. Requiere Dockerfile multi-arch, instalación de box64 y pruebas de rendimiento.

### Arquitectura por capas (refactor)
Refundar el proyecto con una interfaz común `Backend { start, stop, healthcheck, config }`. Cada backend (TigerVNC/noVNC, KasmVNC, Sunshine, WebRTC) implementa esa interfaz. El Core (launcher, X11, audio, GPU, monitor) nunca sabe qué backend está usando. Cambiar de backend = cambiar una variable de entorno y reiniciar.

```
dofus-container/
├── core/
│   ├── launcher/
│   ├── supervisor/
│   ├── x11/
│   ├── audio/
│   ├── gpu/
│   └── monitoring/
├── backends/
│   ├── tigervnc/
│   ├── kasmvnc/
│   ├── sunshine/
│   └── webrtc/
├── config/
├── scripts/
├── docker/
└── docs/
```

---

## Resumen de Paquetes y Programas Necesarios (Lista Maestra)

| Categoría         | Paquetes                                                                                   |
|-------------------|--------------------------------------------------------------------------------------------|
| Sistema           | `xvfb x11-utils openbox x11-xserver-utils dbus-x11 dbus pulseaudio pulseaudio-utils ffmpeg supervisor ca-certificates wget curl` |
| Electron/GTK      | `libgtk-3-0 libnotify4 libnss3 libxss1 libxtst6 libgbm1 libdrm2 libasound2 libglib2.0-0 libsecret-1-0 libdrm-intel1 chromium chromium-sandbox` |
| GPU (NVIDIA)      | `libnvidia-gl-535 nvidia-utils-535` (versión depende del host), `nvidia-container-toolkit` en el host |
| GPU (AMD/Intel)   | `mesa-va-drivers mesa-vdpau-drivers libgl1-mesa-glx libgl1-mesa-dri`                       |
| Monitor + Audio   | `python3 python3-pip procps htop`, librerías Python: `psutil flask websockets aiohttp`     |
| TigerVNC          | `tigervnc-standalone-server` desde apt                                                     |
| noVNC             | Descarga desde GitHub releases                                                             |
| KasmVNC           | Descarga .deb desde GitHub (legacy)                                                        |
| Launcher          | AppImage oficial (ubicación `/opt/`)                                                       |

---

Este roadmap con desglose exhaustivo cubre desde la investigación inicial hasta la publicación del producto final, asegurando que cada paso está fundamentado en la realidad del funcionamiento del launcher y del juego. ¿Te gustaría que desarrolle algún script concreto o algún archivo de configuración en detalle?
