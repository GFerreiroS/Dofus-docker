#!/usr/bin/env python3
"""
Monitor de recursos para el ecosistema Dofus dentro del contenedor.
Expone métricas en /api/metrics y un panel web en /.
"""

import json
import os
import threading
import time
from collections import defaultdict
from datetime import datetime

import psutil
from flask import Flask, jsonify, render_template

app = Flask(__name__)

# ── Configuración ────────────────────────────────────────────────────
REFRESH_INTERVAL = 2  # segundos entre recolecciones
ROOT_NAMES = {"zaap", "Ankama Launcher", "Dofus.x64", "zaap-start.sh"}

# ── Estado global ────────────────────────────────────────────────────
latest_metrics = {
    "timestamp": None,
    "processes": [],
    "totals": {},
    "system": {},
    "gpu": None,
}
_lock = threading.Lock()

_last_io = {}
_last_net = {"bytes_sent": 0, "bytes_recv": 0, "timestamp": time.time()}


def find_root_processes():
    """Busca procesos raíz del ecosistema Dofus."""
    roots = []
    for proc in psutil.process_iter(["pid", "name", "cmdline", "ppid"]):
        try:
            name = proc.info["name"] or ""
            cmdline = " ".join(proc.info["cmdline"] or [])
            if name in ROOT_NAMES or any(n in cmdline for n in ROOT_NAMES):
                roots.append(proc)
        except (psutil.NoSuchProcess, psutil.AccessDenied):
            continue
    return roots


def build_process_tree(root_proc):
    """Construye un árbol de procesos recursivo a partir de una raíz."""
    tree = {"proc": root_proc, "children": []}
    try:
        children = root_proc.children(recursive=True)
        for child in children:
            tree["children"].append({"proc": child, "children": []})
    except (psutil.NoSuchProcess, psutil.AccessDenied):
        pass
    return tree


def process_info(proc):
    """Extrae información legible de un proceso psutil."""
    try:
        with proc.oneshot():
            mem = proc.memory_info()
            io = proc.io_counters() if hasattr(proc, "io_counters") else None
            cpu = proc.cpu_percent(interval=None)
            return {
                "pid": proc.pid,
                "name": proc.name(),
                "cmdline": " ".join(proc.cmdline() or [])[:120],
                "cpu_percent": round(cpu, 2),
                "rss_mb": round(mem.rss / 1024 / 1024, 2),
                "vms_mb": round(mem.vms / 1024 / 1024, 2),
                "status": proc.status(),
                "create_time": datetime.fromtimestamp(proc.create_time()).isoformat(),
                "read_bytes": io.read_bytes if io else 0,
                "write_bytes": io.write_bytes if io else 0,
            }
    except (psutil.NoSuchProcess, psutil.AccessDenied):
        return None


def collect_metrics():
    """Recoge métricas del árbol de procesos y del sistema."""
    global _last_io, _last_net

    roots = find_root_processes()
    process_data = []
    total_cpu = 0.0
    total_rss = 0
    total_vms = 0
    total_read = 0
    total_write = 0
    pids_seen = set()

    for root in roots:
        tree = build_process_tree(root)
        for node in [tree] + tree["children"]:
            proc = node["proc"]
            if proc.pid in pids_seen:
                continue
            pids_seen.add(proc.pid)
            info = process_info(proc)
            if info:
                process_data.append(info)
                total_cpu += info["cpu_percent"]
                total_rss += info["rss_mb"]
                total_vms += info["vms_mb"]
                total_read += info["read_bytes"]
                total_write += info["write_bytes"]

    # Ordenar por uso de CPU descendente
    process_data.sort(key=lambda x: x["cpu_percent"], reverse=True)

    # ── Delta de red del contenedor ──────────────────────────────────
    now = time.time()
    net_io = psutil.net_io_counters()
    elapsed = now - _last_net["timestamp"]
    net_up_kbps = (
        (net_io.bytes_sent - _last_net["bytes_sent"]) / 1024 / elapsed if elapsed > 0 else 0
    )
    net_down_kbps = (
        (net_io.bytes_recv - _last_net["bytes_recv"]) / 1024 / elapsed if elapsed > 0 else 0
    )
    _last_net = {
        "bytes_sent": net_io.bytes_sent,
        "bytes_recv": net_io.bytes_recv,
        "timestamp": now,
    }

    # ── GPU (NVIDIA) opcional ────────────────────────────────────────
    gpu_info = None
    if os.path.exists("/usr/bin/nvidia-smi"):
        try:
            import subprocess
            out = subprocess.check_output(
                [
                    "nvidia-smi",
                    "--query-compute-apps=pid,used_memory",
                    "--format=csv,noheader,nounits",
                ],
                text=True,
                timeout=2,
            )
            gpu_procs = []
            for line in out.strip().splitlines():
                parts = line.split(",")
                if len(parts) == 2:
                    gpu_procs.append(
                        {"pid": int(parts[0].strip()), "used_memory_mb": int(parts[1].strip())}
                    )
            gpu_info = {"processes": gpu_procs}
        except Exception:
            pass

    metrics = {
        "timestamp": datetime.utcnow().isoformat() + "Z",
        "processes": process_data,
        "totals": {
            "cpu_percent": round(total_cpu, 2),
            "rss_mb": round(total_rss, 2),
            "vms_mb": round(total_vms, 2),
            "read_mb": round(total_read / 1024 / 1024, 2),
            "write_mb": round(total_write / 1024 / 1024, 2),
            "net_up_kbps": round(net_up_kbps, 2),
            "net_down_kbps": round(net_down_kbps, 2),
            "count": len(process_data),
        },
        "system": {
            "cpu_count": psutil.cpu_count(),
            "cpu_percent": round(psutil.cpu_percent(interval=None), 2),
            "memory_total_mb": round(psutil.virtual_memory().total / 1024 / 1024, 2),
            "memory_used_mb": round(psutil.virtual_memory().used / 1024 / 1024, 2),
            "memory_percent": psutil.virtual_memory().percent,
        },
        "gpu": gpu_info,
    }

    with _lock:
        latest_metrics.update(metrics)


def collector_loop():
    """Hilo en segundo plano que recoge métricas periódicamente."""
    while True:
        try:
            collect_metrics()
        except Exception as e:
            print(f"[monitor] Error collecting metrics: {e}")
        time.sleep(REFRESH_INTERVAL)


@app.route("/")
def index():
    return render_template("index.html")


@app.route("/api/metrics")
def api_metrics():
    with _lock:
        return jsonify(latest_metrics)


@app.route("/api/processes")
def api_processes():
    roots = find_root_processes()
    trees = []
    for root in roots:
        tree = build_process_tree(root)
        trees.append(process_tree_to_dict(tree))
    return jsonify(trees)


def process_tree_to_dict(node):
    info = process_info(node["proc"])
    return {
        "info": info,
        "children": [process_tree_to_dict(child) for child in node["children"]],
    }


if __name__ == "__main__":
    # Primera recolección para inicializar cpu_percent
    collect_metrics()
    threading.Thread(target=collector_loop, daemon=True).start()
    port = int(os.environ.get("MONITOR_PORT", "5000"))
    app.run(host="0.0.0.0", port=port, debug=False, threaded=True)
