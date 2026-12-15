"""Exercise the relay boundary with an in-memory HTTP connection."""

import importlib.util
import io
from pathlib import Path
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch
from email.message import Message

script = Path(__file__).resolve().parents[1] / "scripts" / "bifrost-relay.py"
spec = importlib.util.spec_from_file_location("bifrost_relay", script)
relay = importlib.util.module_from_spec(spec)
spec.loader.exec_module(relay)


class RelayTest(unittest.TestCase):
    def make_handler(self, method, path, secret=True):
        handler = relay.InferenceRelay.__new__(relay.InferenceRelay)
        handler.command = method
        handler.path = path
        handler.headers = Message()
        if secret:
            handler.headers["X-Isx-Route-Secret"] = "fixture-secret"
        handler.server = SimpleNamespace(
            route_secret=SimpleNamespace(read_bytes=lambda: b"fixture-secret\n"),
            upstream_port=18080,
            virtual_key=SimpleNamespace(read_text=lambda **_: "sk-bf-local-fixture"),
        )
        handler.send_error = Mock()
        handler.send_response = Mock()
        handler.send_header = Mock()
        handler.end_headers = Mock()
        handler.rfile = io.BytesIO(b"{}")
        handler.wfile = io.BytesIO()
        return handler

    def test_unauthenticated_and_management_requests_never_reach_bifrost(self):
        with patch.object(relay.http.client, "HTTPConnection") as upstream:
            anonymous = self.make_handler("GET", "/v1/models", secret=False)
            anonymous.forward()
            anonymous.send_error.assert_called_once_with(403)
            management = self.make_handler("POST", "/api/providers")
            management.forward()
            management.send_error.assert_called_once_with(404)
            upstream.assert_not_called()

    def test_chat_relays_stream_and_keeps_route_headers_on_host(self):
        with patch.object(relay.http.client, "HTTPConnection") as upstream:
            handler = self.make_handler("POST", "/v1/chat/completions")
            handler.headers["Content-Length"] = "2"
            handler.headers["Authorization"] = "fixture-spoofed-key"
            conn = upstream.return_value
            response = conn.getresponse.return_value
            response.status = 200
            response.getheader.return_value = "text/event-stream"
            response.read1.side_effect = [b"data: fixture\n\n", b"data: [DONE]\n\n", b""]
            handler.forward()
            upstream.assert_called_once_with("127.0.0.1", 18080, timeout=120)
            conn.request.assert_called_once_with(
                "POST", "/v1/chat/completions", body=b"{}", headers={"X-Bf-Vk": "sk-bf-local-fixture", "Content-Type": "application/json"}
            )
            self.assertEqual(handler.wfile.getvalue(), b"data: fixture\n\ndata: [DONE]\n\n")
            handler.send_error.assert_not_called()


if __name__ == "__main__":
    unittest.main()
