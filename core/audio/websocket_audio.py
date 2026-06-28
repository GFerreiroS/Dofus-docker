#!/usr/bin/env python3
"""
Native WebSocket audio server for the VNC backend.

Captures the PulseAudio monitor of the dofus_null sink, encodes it to
16-bit stereo PCM with ffmpeg, and broadcasts the raw PCM stream to every
connected WebSocket client. The browser decodes and plays it via the Web
Audio API for low-latency audio.
"""

import asyncio
import os
import signal
import subprocess
import sys
import threading

import websockets

from pulse import PULSE_SINK_NAME, SAMPLE_RATE, setup

AUDIO_WS_HOST = os.environ.get("AUDIO_WS_HOST", "0.0.0.0")
AUDIO_WS_PORT = int(os.environ.get("AUDIO_WS_PORT", "3001"))
CHANNELS = int(os.environ.get("AUDIO_CHANNELS", "2"))

_clients = set()
_ffmpeg_proc = None
_shutdown = threading.Event()


async def _register_client(websocket):
    _clients.add(websocket)
    try:
        await websocket.wait_closed()
    finally:
        _clients.discard(websocket)


def _start_ffmpeg():
    """Start ffmpeg with minimal buffering for low-latency capture."""
    global _ffmpeg_proc
    source = f"{PULSE_SINK_NAME}.monitor"
    cmd = [
        "ffmpeg",
        "-y",
        "-fflags", "nobuffer",
        "-flags", "low_delay",
        "-probesize", "32",
        "-analyzeduration", "0",
        "-f", "pulse",
        "-i", source,
        "-acodec", "pcm_s16le",
        "-ar", str(SAMPLE_RATE),
        "-ac", str(CHANNELS),
        "-f", "s16le",
        "pipe:1",
    ]
    print(f"[audio-ws] Starting ffmpeg: {' '.join(cmd)}", flush=True)
    _ffmpeg_proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=4096,
    )


async def _ffmpeg_reader_loop(loop):
    """Read PCM from ffmpeg and push to clients immediately (no buffer)."""
    while not _shutdown.is_set():
        data = await loop.run_in_executor(None, _ffmpeg_proc.stdout.read1, 4096)
        if not data:
            if _ffmpeg_proc.poll() is not None:
                print("[audio-ws] ffmpeg exited", file=sys.stderr, flush=True)
                break
            continue
        if _clients:
            await asyncio.gather(
                *[c.send(data) for c in _clients.copy()],
                return_exceptions=True,
            )


async def _serve(websocket):
    await _register_client(websocket)


def _signal_handler():
    _shutdown.set()
    if _ffmpeg_proc is not None:
        try:
            _ffmpeg_proc.terminate()
        except Exception:
            pass


async def main():
    print("[audio-ws] Setting up PulseAudio...", flush=True)
    if not setup():
        print("[audio-ws] ERROR: PulseAudio setup failed", file=sys.stderr, flush=True)
        sys.exit(1)

    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, _signal_handler)

    _start_ffmpeg()

    print(f"[audio-ws] Listening on ws://{AUDIO_WS_HOST}:{AUDIO_WS_PORT}/", flush=True)
    async with websockets.serve(_serve, AUDIO_WS_HOST, AUDIO_WS_PORT):
        await _ffmpeg_reader_loop(loop)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        _signal_handler()