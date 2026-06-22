#!/usr/bin/env python3
"""
Servidor de audio para el contenedor Dofus.

1. Arranca/verifica PulseAudio.
2. Carga un sink nulo si no hay tarjeta de sonido.
3. Usa ffmpeg para capturar el monitor del sink y codificarlo a MP3.
4. Sirve el stream MP3 por HTTP para reproducir en el navegador.
"""

import os
import subprocess
import sys
import threading
import time
from queue import Queue

from flask import Flask, Response, render_template

app = Flask(__name__)

# ── Configuración ────────────────────────────────────────────────────
PULSE_SINK_NAME = "dofus_null"
AUDIO_PORT = int(os.environ.get("AUDIO_PORT", "3000"))
SAMPLE_RATE = int(os.environ.get("AUDIO_SAMPLE_RATE", "44100"))
BITRATE = os.environ.get("AUDIO_BITRATE", "128k")
BUFFER_SIZE = int(os.environ.get("AUDIO_BUFFER_SIZE", "64"))  # kB

# Cola circular compartida para los clientes HTTP
_audio_buffer = Queue(maxsize=BUFFER_SIZE)
_ffmpeg_proc = None
_pulse_ready = threading.Event()


def run_cmd(cmd, check=True):
    """Ejecuta un comando y devuelve stdout."""
    try:
        result = subprocess.run(
            cmd, capture_output=True, text=True, check=check, timeout=10
        )
        return result.stdout.strip()
    except subprocess.CalledProcessError as e:
        print(f"[audio] Command failed: {' '.join(cmd)}\n{e.stderr.strip()}", file=sys.stderr)
        return ""


def run_shell_cmd(cmd, check=True):
    """Ejecuta un comando de shell y devuelve stdout+stderr combinado."""
    try:
        result = subprocess.run(
            cmd, shell=True, capture_output=True, text=True, check=check, timeout=10
        )
        return (result.stdout + result.stderr).strip()
    except subprocess.CalledProcessError as e:
        print(f"[audio] Shell command failed: {cmd}\n{e.stderr.strip()}", file=sys.stderr)
        return ""


def setup_pulseaudio():
    """Asegura que PulseAudio está corriendo y con un sink nulo cargado."""
    print("[audio] Setting up PulseAudio...")

    # Si no hay daemon disponible, arrancamos uno en foreground bajo este proceso
    if not run_cmd(["pulseaudio", "--check"], check=False):
        print("[audio] Starting PulseAudio daemon...")
        subprocess.Popen(
            ["pulseaudio", "--daemonize=no", "--log-target=stderr", "--disallow-exit"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    # Esperar a que pactl responda
    for _ in range(30):
        if run_cmd(["pactl", "list", "sinks", "short"], check=False):
            print("[audio] PulseAudio daemon ready")
            break
        time.sleep(0.5)
    else:
        print("[audio] ERROR: PulseAudio did not become ready")
        return False

    # Dar tiempo a que los módulos por defecto (module-always-sink, etc.) se estabilicen
    time.sleep(2)

    # Descargar cualquier sink nulo previo (p.ej. auto_null) para evitar conflictos
    run_cmd(["pactl", "unload-module", "module-null-sink"], check=False)

    # Cargar módulo null-sink si no existe ya
    sinks = run_cmd(["pactl", "list", "sinks", "short"], check=False)
    if PULSE_SINK_NAME not in sinks:
        print(f"[audio] Loading null sink '{PULSE_SINK_NAME}'...")
        cmd_str = (
            f"pactl load-module module-null-sink "
            f"sink_name={PULSE_SINK_NAME} "
            f"sink_properties=device.description=DofusVirtualAudio "
            f"rate={SAMPLE_RATE}"
        )
        run_shell_cmd(cmd_str, check=False)

    # Configurar como sink por defecto
    run_cmd(["pactl", "set-default-sink", PULSE_SINK_NAME], check=False)

    _pulse_ready.set()
    print("[audio] PulseAudio ready")


def ffmpeg_streamer():
    """Hilo que ejecuta ffmpeg y alimenta el buffer compartido."""
    global _ffmpeg_proc

    _pulse_ready.wait()
    time.sleep(1)

    source = f"{PULSE_SINK_NAME}.monitor"
    cmd = [
        "ffmpeg",
        "-y",
        "-f", "pulse",
        "-i", source,
        "-acodec", "libmp3lame",
        "-ar", str(SAMPLE_RATE),
        "-ac", "2",
        "-b:a", BITRATE,
        "-bufsize", "960k",
        "-f", "mp3",
        "pipe:1",
    ]

    print(f"[audio] Starting ffmpeg: {' '.join(cmd)}")
    _ffmpeg_proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=8192,
    )

    while True:
        chunk = _ffmpeg_proc.stdout.read(4096)
        if not chunk:
            print("[audio] ffmpeg stream ended, restarting in 2s...")
            time.sleep(2)
            ffmpeg_streamer()
            return

        # Mantener un buffer circular
        if _audio_buffer.full():
            try:
                _audio_buffer.get_nowait()
            except Exception:
                pass
        try:
            _audio_buffer.put_nowait(chunk)
        except Exception:
            pass


@app.route("/")
def index():
    return render_template("audio.html")


@app.route("/stream.mp3")
def stream_mp3():
    """Sirve el stream MP3 a los navegadores."""
    def generate():
        # Enviar unos cuantos chunks iniciales para reducir el silencio al inicio
        prebuffer = []
        for _ in range(min(8, _audio_buffer.qsize())):
            try:
                prebuffer.append(_audio_buffer.get_nowait())
            except Exception:
                break

        # Reponer esos chunks en la cola para que otros clientes también los reciban
        for chunk in prebuffer:
            yield chunk
            try:
                _audio_buffer.put_nowait(chunk)
            except Exception:
                pass

        last_index = 0
        while True:
            try:
                chunk = _audio_buffer.get(timeout=5)
                yield chunk
            except Exception:
                time.sleep(0.1)

    return Response(
        generate(),
        mimetype="audio/mpeg",
        headers={
            "Cache-Control": "no-cache",
            "Pragma": "no-cache",
            "icy-name": "Dofus Container Audio",
        },
    )


if __name__ == "__main__":
    setup_pulseaudio()
    threading.Thread(target=ffmpeg_streamer, daemon=True).start()
    app.run(host="0.0.0.0", port=AUDIO_PORT, debug=False, threaded=True)
