#!/usr/bin/env python3
"""
Lightweight EPA proxy server - replaces nsgcepa on localhost:3118.

Handles the browser's Image-based EPA protocol by proxying requests
to a real nsgcepa.real instance running on port 3119 (via port_redirect.so).

Architecture:
  Browser (nsg-epa.js) <--HTTP/Image--> epa_server.py:3118 <--HTTP/Image--> nsgcepa.real:3119

The browser extension prevents the nsgcepa:// protocol handler dialog on KDE.
This server starts nsgcepa.real (redirected to port 3119) and proxies all
browser requests to it.

For authorized security testing only.

Usage:
    python3 epa_server.py [--port 3118]
"""

import argparse
import http.server
import io
import os
import signal
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request


NSGCEPA_PORT = 3119
NSGCEPA_REAL = "/opt/Citrix/Browser-EPA/nsgcepa.real"
EPA_OVERRIDE = "/opt/Citrix/Browser-EPA/epa_override.so"
PORT_REDIRECT = None  # Set at startup


def find_port_redirect():
    """Find the port_redirect.so library."""
    candidates = [
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "src", "port_redirect.so"),
        "/opt/Citrix/Browser-EPA/port_redirect.so",
        "/tmp/port_redirect.so",
    ]
    for path in candidates:
        if os.path.exists(path):
            return path
    return None


def find_epa_override():
    """Find the epa_override.so library."""
    candidates = [
        EPA_OVERRIDE,
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "src", "epa_override.so"),
        "/tmp/epa_override.so",
    ]
    for path in candidates:
        if os.path.exists(path):
            return path
    return None


# Minimal GIF generator
def make_gif(height=1):
    """Create a minimal valid GIF89a with given height."""
    buf = io.BytesIO()
    buf.write(b'GIF89a')
    buf.write(struct.pack('<HH', 1, height))
    buf.write(b'\x80\x00\x00')
    buf.write(b'\x00\x00\x00\xff\xff\xff')
    buf.write(b'\x2c')
    buf.write(struct.pack('<HHHH', 0, 0, 1, height))
    buf.write(b'\x00\x02\x02\x4c\x01\x00\x3b')
    return buf.getvalue()


GIF_1 = make_gif(1)
GIF_2 = make_gif(2)
GIF_4 = make_gif(4)


class NsgcepaManager:
    """Manages the nsgcepa.real child process."""

    def __init__(self):
        self.proc = None
        self.lock = threading.Lock()
        self.ready = False

    def start(self, nsgcepa_url=None):
        """Start nsgcepa.real on the redirected port.

        Args:
            nsgcepa_url: Full nsgcepa:// URL (may include host/secureToken for EPA-as-factor).
                         Defaults to 'nsgcepa://nsgcepa' if not provided.
        """
        if nsgcepa_url is None:
            nsgcepa_url = "nsgcepa://nsgcepa"

        with self.lock:
            if self.proc and self.proc.poll() is None:
                return True  # Already running

            if not os.path.exists(NSGCEPA_REAL):
                print(f"[NSGCEPA] {NSGCEPA_REAL} not found")
                return False

            env = os.environ.copy()

            # LD_PRELOAD: port redirect + EPA override
            preloads = []
            if PORT_REDIRECT:
                preloads.append(PORT_REDIRECT)
            override = find_epa_override()
            if override:
                preloads.append(override)
            if preloads:
                env["LD_PRELOAD"] = ":".join(preloads)

            env["EPA_REDIRECT_PORT"] = str(NSGCEPA_PORT)
            env.setdefault("DISPLAY", ":0")

            print(f"[NSGCEPA] Starting nsgcepa.real (port {NSGCEPA_PORT})")
            print(f"[NSGCEPA] URL: {nsgcepa_url[:80]}")
            print(f"[NSGCEPA] LD_PRELOAD={env.get('LD_PRELOAD', 'none')}")

            try:
                self.proc = subprocess.Popen(
                    [NSGCEPA_REAL, nsgcepa_url],
                    env=env,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                # Wait for nsgcepa to bind
                time.sleep(2)
                self.ready = self.proc.poll() is None
                if self.ready:
                    print(f"[NSGCEPA] Started (PID {self.proc.pid})")
                else:
                    print(f"[NSGCEPA] Exited with code {self.proc.returncode}")
                return self.ready
            except Exception as e:
                print(f"[NSGCEPA] Failed to start: {e}")
                return False

    def stop(self):
        with self.lock:
            if self.proc and self.proc.poll() is None:
                self.proc.terminate()
                try:
                    self.proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
                print("[NSGCEPA] Stopped")
            self.proc = None
            self.ready = False

    def is_running(self):
        with self.lock:
            return self.proc is not None and self.proc.poll() is None


nsgcepa_mgr = NsgcepaManager()


def proxy_to_nsgcepa(path):
    """Forward a request to nsgcepa.real on the redirected port."""
    url = f"http://127.0.0.1:{NSGCEPA_PORT}{path}"
    try:
        req = urllib.request.Request(url)
        resp = urllib.request.urlopen(req, timeout=10)
        return resp.read(), resp.status, resp.headers.get("Content-Type", "image/gif")
    except urllib.error.URLError as e:
        print(f"[PROXY] Error forwarding to nsgcepa: {e}")
        return None, 502, "text/plain"
    except Exception as e:
        print(f"[PROXY] Unexpected error: {e}")
        return None, 500, "text/plain"


class EPARequestHandler(http.server.BaseHTTPRequestHandler):
    """HTTP handler that proxies browser EPA requests to nsgcepa.real."""

    def log_message(self, fmt, *args):
        print(f"[HTTP] {fmt % args}")

    def send_gif(self, data):
        self.send_response(200)
        self.send_header("Content-Type", "image/gif")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache, no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path_part = self.path.split("?")[0].strip("/")

        if path_part == "NOP":
            self.send_gif(GIF_2)
            return

        if path_part == "launch":
            # Extension tells us to launch nsgcepa.real with the full URL
            qs = urllib.parse.urlparse(self.path).query
            params = urllib.parse.parse_qs(qs)
            nsgcepa_url = params.get("url", ["nsgcepa://nsgcepa"])[0]
            print(f"[LAUNCH] Extension requested launch: {nsgcepa_url[:80]}")
            # Kill old instance and start fresh with the full URL
            nsgcepa_mgr.stop()
            time.sleep(0.5)
            ok = nsgcepa_mgr.start(nsgcepa_url)
            if ok:
                self.send_gif(GIF_2)
            else:
                self.send_gif(GIF_1)
            return

        if path_part == "sepa":
            if not nsgcepa_mgr.is_running():
                print("[SEPA] Starting nsgcepa.real...")
                nsgcepa_mgr.start()
                time.sleep(1)

        # Proxy everything to nsgcepa.real
        if nsgcepa_mgr.is_running():
            data, status, ctype = proxy_to_nsgcepa(self.path)
            if data is not None:
                self.send_response(status)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Access-Control-Allow-Origin", "*")
                self.end_headers()
                self.wfile.write(data)
                return

        # Fallback: if nsgcepa.real is not available, try direct bypass
        print(f"[FALLBACK] nsgcepa not available for {path_part}")
        if path_part == "sepa":
            self.send_gif(GIF_2)  # "Started"
        elif path_part == "repa":
            self.send_gif(GIF_4)  # "Passed" (may not work without actual /epas)
        else:
            self.send_gif(GIF_1)

    def do_OPTIONS(self):
        self.send_response(200)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.end_headers()


def main():
    global PORT_REDIRECT

    parser = argparse.ArgumentParser(description="Citrix EPA Proxy Server")
    parser.add_argument("--port", type=int, default=3118)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--nsgcepa-port", type=int, default=3119)
    args = parser.parse_args()

    global NSGCEPA_PORT
    NSGCEPA_PORT = args.nsgcepa_port

    PORT_REDIRECT = find_port_redirect()
    if PORT_REDIRECT:
        print(f"[INIT] port_redirect.so: {PORT_REDIRECT}")
    else:
        print("[INIT] WARNING: port_redirect.so not found, nsgcepa proxy won't work")
        print("[INIT] Will use fallback direct bypass mode")

    override = find_epa_override()
    if override:
        print(f"[INIT] epa_override.so: {override}")
    else:
        print("[INIT] WARNING: epa_override.so not found")

    # Kill any existing nsgcepa
    subprocess.run(["pkill", "-f", "nsgcepa"], capture_output=True)
    time.sleep(0.5)

    server = http.server.HTTPServer((args.host, args.port), EPARequestHandler)
    print(f"[EPA Server] Listening on {args.host}:{args.port}")
    print(f"[EPA Server] nsgcepa.real will use port {NSGCEPA_PORT}")

    def cleanup(sig, frame):
        nsgcepa_mgr.stop()
        sys.exit(0)

    signal.signal(signal.SIGINT, cleanup)
    signal.signal(signal.SIGTERM, cleanup)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        nsgcepa_mgr.stop()
        server.server_close()


if __name__ == "__main__":
    main()
