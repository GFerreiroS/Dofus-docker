#!/usr/bin/env python3
"""Wrapper to keep Electron app alive under supervisor."""
import os
import signal
import subprocess
import sys

def main():
    # Get the command from arguments
    cmd = sys.argv[1:]
    if not cmd:
        return 1
    
    # Start the process
    proc = subprocess.Popen(cmd)
    
    # Forward signals
    def signal_handler(sig, frame):
        proc.terminate()
        proc.wait()
        sys.exit(0)
    
    signal.signal(signal.SIGTERM, signal_handler)
    signal.signal(signal.SIGINT, signal_handler)
    
    # Wait for the process
    proc.wait()
    return proc.returncode

if __name__ == '__main__':
    sys.exit(main())