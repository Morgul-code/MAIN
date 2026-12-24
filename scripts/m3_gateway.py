"""Loopback-only HTTPS bridge for the synthetic MAIN laboratory. No public bind option."""
import json
import os
import select
import ssl
import struct
import subprocess
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, HTTPServer

LIMIT = 360 * 1024
MAX_REPLY = 16 * 1024 * 1024


def read_exact(pipe, count):
    end = time.monotonic() + 8
    data = bytearray()
    while len(data) < count:
        if not select.select([pipe], [], [], max(0, end - time.monotonic()))[0]:
            raise TimeoutError
        chunk = os.read(pipe.fileno(), min(65536, count - len(data)))
        if not chunk:
            raise EOFError
        data.extend(chunk)
    return bytes(data)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_error(self, code, *args):
        self.respond(code, b'{}')

    def respond(self, code, payload):
        self.close_connection = True
        self.send_response_only(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        port = self.server.server_port
        if self.path != "/v1/device" or self.headers.get_all("Host") != [f"127.0.0.1:{port}"]:
            return self.send_error(404)
        sizes = self.headers.get_all("Content-Length") or []
        if ("Transfer-Encoding" in self.headers or "Content-Encoding" in self.headers or
                self.headers.get_all("Content-Type") != ["application/json"] or
                len(sizes) != 1 or len(sizes[0]) > 7 or not sizes[0].isascii() or not sizes[0].isdigit()):
            return self.send_error(400)
        size = int(sizes[0])
        if size < 2 or size > LIMIT:
            return self.send_error(413)
        body = self.rfile.read(size)
        if len(body) != size:
            return self.send_error(400)
        # One request at a time. Never reuse the pipe after an ambiguous failure.
        process = self.server.process
        try:
            process.stdin.write(struct.pack(">I", size) + body)
            process.stdin.flush()
            length, = struct.unpack(">I", read_exact(process.stdout, 4))
            if not 0 < length <= MAX_REPLY:
                raise ValueError
            response = read_exact(process.stdout, length)
        except (ValueError, EOFError, OSError):
            raise SystemExit("MAINServer stopped")
        if self.server.drop_next_ack:
            # Exercise loss of a successful transactional response after SQLite COMMIT.
            ack = json.loads(response)
            if ack.get("committed") is True and ack.get("proof") and ack.get("epoch"):
                self.server.drop_next_ack = False
                self.close_connection = True
                return
        self.respond(200, response)


class Gateway(HTTPServer):
    allow_reuse_address = True

    def __init__(self, root, binary, port=0):
        self.drop_next_ack = False
        self.recent = deque()
        self.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.tls.minimum_version = ssl.TLSVersion.TLSv1_3
        self.tls.load_cert_chain(root / "host/server.pem", root / "host/server.key")
        self.tls.num_tickets = 0
        super().__init__(("127.0.0.1", port), Handler)
        self.process = subprocess.Popen([binary, "--gateway"], cwd=root, stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, env={"PATH": "/usr/bin:/bin"})
        (root / "port").write_text(str(self.server_port), encoding="ascii")

    def get_request(self):
        connection, address = super().get_request()
        now = time.monotonic()
        while self.recent and self.recent[0] < now - 10:
            self.recent.popleft()
        if len(self.recent) >= 360:
            connection.close()
            raise ConnectionAbortedError
        self.recent.append(now)
        connection.settimeout(4)
        try:
            return self.tls.wrap_socket(connection, server_side=True), address
        except BaseException:
            connection.close()
            raise

    def handle_error(self, request, client_address):
        pass  # No request bodies, TLS details, credentials or application messages in logs.

    def server_close(self):
        super().server_close()
        if process := getattr(self, "process", None):
            process.stdin.close()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            process.stdout.close()
