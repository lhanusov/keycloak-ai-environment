#!/usr/bin/env python3
"""Expose only Bifrost inference to an authenticated ISX host route."""

import hmac
import http.client
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class InferenceRelay(BaseHTTPRequestHandler):
    max_body = 32 * 1024 * 1024
    allowed = {("GET", "/v1/models"), ("POST", "/v1/chat/completions")}

    def do_GET(self):
        self.forward()

    def do_POST(self):
        self.forward()

    def log_message(self, *_):
        pass

    def forward(self):
        try:
            expected = self.server.route_secret.read_bytes().strip()
        except OSError:
            expected = b""
        presented = self.headers.get_all("X-Isx-Route-Secret", [])
        if not expected or len(presented) != 1 or not hmac.compare_digest(
            presented[0].encode("latin-1"), expected
        ):
            self.send_error(403)
            return
        if (self.command, self.path) not in self.allowed:
            self.send_error(404)
            return
        body = None
        if self.command == "POST":
            length = self.headers.get("Content-Length", "")
            if self.headers.get("Transfer-Encoding") or not length.isascii() or not length.isdecimal() or len(length) > 8:
                self.send_error(411)
                return
            size = int(length)
            if size > self.max_body:
                self.send_error(413)
                return
            body = self.rfile.read(size)
            if len(body) != size:
                self.send_error(400)
                return

        upstream = http.client.HTTPConnection("127.0.0.1", self.server.upstream_port, timeout=120)
        started = False
        try:
            virtual_key = self.server.virtual_key.read_text(encoding="ascii").strip()
            if not virtual_key.startswith("sk-bf-") or any(c.isspace() for c in virtual_key):
                self.send_error(503)
                return
            headers = {"X-Bf-Vk": virtual_key}
            if body is not None:
                headers["Content-Type"] = "application/json"
            upstream.request(self.command, self.path, body=body, headers=headers)
            response = upstream.getresponse()
            # Keep redirects or upstream authentication messages inside the host.
            if 300 <= response.status < 400:
                self.send_error(502)
                return
            self.send_response(response.status)
            self.send_header("Content-Type", response.getheader("Content-Type", "application/json"))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            started = True
            while chunk := response.read1(65536):
                self.wfile.write(chunk)
        except (OSError, http.client.HTTPException):
            if not started:
                self.send_error(502)
        finally:
            upstream.close()


if __name__ == "__main__":
    listen_port, upstream_port, route_secret, virtual_key = sys.argv[1:]
    with ThreadingHTTPServer(("127.0.0.1", int(listen_port)), InferenceRelay) as server:
        server.upstream_port = int(upstream_port)
        server.route_secret = Path(route_secret)
        server.virtual_key = Path(virtual_key)
        server.serve_forever()
