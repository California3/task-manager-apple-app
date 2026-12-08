"""An isolated HTTPS/SSE peer for the native simulator flow. All state is in memory."""
import argparse
import json
import ssl
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit


class Chat:
    def __init__(self):
        self.condition = threading.Condition()
        self.turns = [self.turn("assistant", "Ready for a message")]

    @staticmethod
    def turn(role, text):
        return {"uuid": str(uuid.uuid4()), "type": role, "message": {"content": text}}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/api/health":
            self.reply(200, {"ok": True, "known_statuses": []})
        elif path == "/api/claudes":
            self.reply(200, {"sessions": [{"id": "sample", "title": "Sample chat", "runner": "sdk"}]})
        elif path == "/api/claudes/sample/messages":
            with self.server.chat.condition:
                self.reply(200, {"messages": list(self.server.chat.turns), "has_more": False})
        elif path == "/api/claudes/sample/jsonl-stream":
            self.stream()
        else:
            self.reply(404, {})

    def stream(self):
        chat = self.server.chat
        with chat.condition:
            cursor = len(chat.turns)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        try:
            self.wfile.write(b": connected\n\n")
            marker = chat.turn("assistant", "Live channel ready")
            ready = json.dumps({"type": "jsonl", "events": [marker]}).encode()
            self.wfile.write(b"data: " + ready + b"\n\n")
            self.wfile.flush()
            while True:
                with chat.condition:
                    chat.condition.wait_for(lambda: len(chat.turns) > cursor, timeout=1)
                    batch = chat.turns[cursor:]
                    cursor += len(batch)
                frame = json.dumps({"type": "jsonl", "events": batch}).encode()
                self.wfile.write(b"data: " + frame + b"\n\n" if batch else b": heartbeat\n\n")
                self.wfile.flush()
        except OSError:
            pass  # The simulator closed its stream.

    def do_POST(self):
        if self.path != "/api/claudes/sample/sdk/message":
            return self.reply(404, {})
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        length = int(self.headers.get("Content-Length", 0))
        if not 0 < length <= 8192:
            return self.reply(400, {})
        message = json.loads(self.rfile.read(length))["text"]
        chat = self.server.chat
        with chat.condition:
            chat.turns.extend([chat.turn("user", message), chat.turn("assistant", "Received " + message)])
            chat.condition.notify_all()
        self.reply(200, {"ok": True})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("certificate")
    parser.add_argument("key")
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", 18443), Handler)
    server.chat = Chat()
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.certificate, args.key)
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
