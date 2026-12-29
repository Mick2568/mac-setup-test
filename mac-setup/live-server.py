#!/usr/bin/env python3
"""Live-test 用的假伺服器：origin（claim／訂閱／守護／DMG）與假節點（HTTP proxy）。
只由 mac-setup/live-test.sh 在 GitHub Actions macOS 測試機啟動。"""
import json
import os
import socket
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

GOOD_CODE = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
TOKEN = "token_abcdefghijklmnopqrst"
DMG_ARM = "Clash.Verge_2.5.10_aarch64.dmg"
DMG_X64 = "Clash.Verge_2.5.10_x64.dmg"


def subscription_yaml(phys_ip, node_port):
    # 只有 where 走假節點；其他照常直連，否則測試機跟 GitHub 斷線幾分鐘就會被取消。
    return f"""mixed-port: 7897
allow-lan: false
mode: rule
log-level: info
dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  nameserver:
    - 114.114.114.114
  fallback:
    - 223.5.5.5
proxies:
  - name: live-node
    type: http
    server: {phys_ip}
    port: {node_port}
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - live-node
rules:
  - DOMAIN,where.twmac.test,Proxy
  - MATCH,DIRECT
"""


class OriginHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        return

    def _send(self, status, body=b"", ctype="text/plain", extra=None):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        if extra:
            for key, value in extra.items():
                self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self):
        self._handle()

    def do_GET(self):
        self._handle()

    def _send_file(self, path):
        size = os.path.getsize(path)
        start, end, status = 0, size - 1, 200
        rng = self.headers.get("Range")
        extra = {"Accept-Ranges": "bytes"}
        if rng and rng.startswith("bytes="):
            spec = rng[6:].split(",")[0].strip()
            a, _, b = spec.partition("-")
            try:
                start = int(a) if a else 0
                end = int(b) if b else size - 1
            except ValueError:
                start, end = 0, size - 1
            if start < 0 or start >= size or end < start:
                self._send(416, b"", extra={"Content-Range": f"bytes */{size}"})
                return
            end = min(end, size - 1)
            status = 206
            extra["Content-Range"] = f"bytes {start}-{end}/{size}"
        length = end - start + 1
        self.send_response(status)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(length))
        for key, value in extra.items():
            self.send_header(key, value)
        self.end_headers()
        if self.command == "HEAD":
            return
        with open(path, "rb") as handle:
            handle.seek(start)
            left = length
            while left > 0:
                chunk = handle.read(min(65536, left))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)

    def _handle(self):
        path = self.path.split("?", 1)[0]
        port = self.server.server_address[1]
        if path == "/health":
            self._send(200, b"ok")
        elif path == "/setup/where":
            self._send(200, json.dumps({"country": "CN"}).encode(), "application/json")
        elif path == "/check":
            self._send(200, b"<!doctype html><title>TWMac check</title>ok", "text/html; charset=utf-8")
        elif path == "/download/twmac-netguard-mac.bash":
            with open(self.server.guard_path, "rb") as handle:
                self._send(200, handle.read(), "application/octet-stream")
        elif path == "/s/" + TOKEN:
            body = subscription_yaml(self.server.phys_ip, self.server.node_port).encode()
            self._send(200, body, "text/yaml; charset=utf-8")
        elif path.startswith("/bad/get/"):
            self._send(200, b"not a real dmg" * 64, "application/octet-stream")
        elif path.startswith("/get/"):
            parts = path.split("/")
            name = parts[-1]
            code = parts[-2] if len(parts) >= 4 else ""
            if code == GOOD_CODE and name == self.server.dmg_name and os.path.isfile(self.server.fixture_path):
                self._send_file(self.server.fixture_path)
            else:
                self._send(404, b"not found")
        else:
            self._send(404, b"not found")

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        if path != "/setup/claim":
            self._send(404, b"not found")
            return
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        raw = self.rfile.read(length) if length > 0 else b""
        try:
            code = json.loads(raw.decode("utf-8")).get("code")
        except Exception:
            code = None
        if code != GOOD_CODE:
            self._send(404, b'{"ok":false}', "application/json")
            return
        port = self.server.server_address[1]
        url = f"http://127.0.0.1:{port}/s/{TOKEN}"
        self._send(200, json.dumps({"url": url}, separators=(",", ":")).encode(), "application/json")


def run_origin(port_file, fixture_path, guard_path, phys_ip, node_port, dmg_name):
    server = ThreadingHTTPServer(("127.0.0.1", 0), OriginHandler)
    server.fixture_path = fixture_path
    server.guard_path = guard_path
    server.phys_ip = phys_ip
    server.node_port = int(node_port)
    server.dmg_name = dmg_name
    with open(port_file + ".tmp", "w") as handle:
        handle.write(str(server.server_address[1]))
    os.replace(port_file + ".tmp", port_file)
    server.serve_forever()


def read_head(conn):
    data = b""
    while b"\r\n\r\n" not in data and len(data) < 16384:
        chunk = conn.recv(4096)
        if not chunk:
            break
        data += chunk
    return data


def handle_node(conn, hit_path):
    try:
        conn.settimeout(8)
        data = read_head(conn)
        # Clash 走 HTTP 代理時先送 CONNECT 建立通道，回 200 後才會送真正的請求。
        if data.startswith(b"CONNECT where.twmac.test:"):
            conn.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            data = read_head(conn)
        first = data.split(b"\r\n", 1)[0].decode("latin1", "replace")
        if "where.twmac.test" in data.decode("latin1", "replace"):
            body = b'{"country":"TW"}'
            resp = (
                b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                + f"Content-Length: {len(body)}\r\n".encode()
                + b"Connection: close\r\n\r\n"
                + body
            )
            conn.sendall(resp)
            if hit_path:
                with open(hit_path, "a") as handle:
                    handle.write("tw\n")
        else:
            conn.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            if hit_path:
                with open(hit_path, "a") as handle:
                    handle.write(first.split(" ")[0] + "\n")
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass


def run_node(host, port_file, hit_path):
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((host, 0))
    sock.listen(32)
    with open(port_file + ".tmp", "w") as handle:
        handle.write(str(sock.getsockname()[1]))
    os.replace(port_file + ".tmp", port_file)
    while True:
        conn, _ = sock.accept()
        threading.Thread(target=handle_node, args=(conn, hit_path), daemon=True).start()


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "origin" and len(sys.argv) >= 8:
        run_origin(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6], sys.argv[7])
    elif mode == "node" and len(sys.argv) >= 5:
        run_node(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        print("usage: live-server.py origin|node ...", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
