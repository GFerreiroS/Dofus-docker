#!/usr/bin/env python3
"""
Legacy HTTP MP3 audio server (kept for compatibility).

This is the original Flask-based MP3 stream. The new native audio path uses
websocket_audio.py, but users can still open /stream.mp3 from the gateway UI.
"""

import os
import subprocess
import sys
import threading
import time
from queue import Queue

from flask import Flask, Response, render_template

from pulse import PULSE_SINK_NAME, SAMPLE_RATE, setup

app = Flask(__name__)

AUDIO_PORT = int(os.environ.get("AUDIO_HTTP_PORT", os.environ.get("AUDIO_PORT", "3000")))
BITRATE = os.environ.get("AUDIO_BITRATE", "128k")
BUFFER_SIZE = int(os.environ.get("AUDIO_BUFFER_SIZE", "64"))

_audio_buffer = Queue(maxsize=BUFFER_SIZE)
_ffmpeg_proc = None
_pulse_ready = threading.Event()


def setup_pulseaudio():
    print("[audio-http] Setting up PulseAudio...")
    if not setup():
        print("[audio-http] ERROR: PulseAudio setup failed")
        return False
    _pulse_ready.set()
    print("[audio-http] PulseAudio ready")


def ffmpeg_streamer():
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

    print(f"[audio-http] Starting ffmpeg: {' '.join(cmd)}")
    _ffmpeg_proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=8192,
    )

    while True:
        chunk = _ffmpeg_proc.stdout.read(4096)
        if not chunk:
            print("[audio-http] ffmpeg stream ended, restarting in 2s...")
            time.sleep(2)
            ffmpeg_streamer()
            return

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
    def generate():
        prebuffer = []
        for _ in range(min(8, _audio_buffer.qsize())):
            try:
                prebuffer.append(_audio_buffer.get_nowait())
            except Exception:
                break

        for chunk in prebuffer:
            yield chunk
            try:
                _audio_buffer.put_nowait(chunk)
            except Exception:
                pass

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
