"""Loopback-only HTTPS peer with independent synthetic sessions for client checks."""
import argparse
import json
from email.parser import BytesParser
from email.policy import default
import ssl
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit


class Chat:
    def __init__(self, sid):
        self.sid = sid
        self.runner = "codex" if sid == "paused-codex" else "sdk"
        self.running = not sid.startswith("paused")
        self.replying = sid == "working"
        self.condition = threading.Condition()
        self.model = "orbit"
        self.used = 250
        self.turns = [self.turn("assistant", "Ready for a message")]
        if sid == "reading":
            self.turns = [dict(self.turn("assistant", f"Field note {n}: the next observation follows the marked trail."),
                               uuid=f"read-{n:02d}") for n in range(1, 41)]
        elif sid == "garden":
            self.turns = [dict(self.turn("assistant", "Garden journal: seedlings opened today."), uuid="garden-intro")]
        self.archive = self.turn("assistant", "Archived checkpoint")
        self.archive["uuid"] = "archived-checkpoint"
        self.pins = {self.archive["uuid"]: {"uuid": self.archive["uuid"], "preview": "Archived checkpoint",
                                            "text": "Archived checkpoint"}}
        self.frames = []

    @staticmethod
    def turn(role, text):
        return {"uuid": str(uuid.uuid4()), "type": role, "message": {"content": text}}

    def state(self):
        return {"id": self.sid, "title": "Sample chat" if self.sid == "sample" else self.sid.title(),
                "model": self.model, "runner": self.runner, "running": self.running,
                "replying": self.replying, "locked": False}

    def receive(self, text):
        if text == "/compact":
            self.used = 50
            self.frames.extend([{"type": "sdk_busy", "busy": True}, {"type": "sdk_busy", "busy": False}])
        else:
            turns = [self.turn("user", text), self.turn("assistant", "Received " + text)]
            self.turns.extend(turns)
            self.frames.append({"type": "jsonl", "events": turns})
        self.condition.notify_all()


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

    def route(self):
        url = urlsplit(self.path)
        instance, _, path = url.path.partition("/api/")
        with self.server.store_lock:
            if instance not in self.server.instances:
                self.server.instances[instance] = {sid: Chat(sid) for sid in ("sample", "working", "paused", "paused-codex", "reading", "garden")}
            return self.server.instances[instance], path.split("/"), parse_qs(url.query), instance

    def do_GET(self):
        chats, path, query, instance = self.route()
        if path == ["health"]:
            return self.reply(200, {"ok": True, "known_statuses": []})
        if path == ["skills"]:
            names = ["blue-notes"] if instance == "/blue" else ["review-notes", "outline"]
            query_text = query.get("q", [""])[0].lower()
            return self.reply(200, {"skills": [{"name": name, "description": "Work with notes"} for name in names
                                                if query_text in name or query_text in "work with notes"]})
        if path[0] == "tasks":
            rows = [{"id": "job-" + sid, "type": "bg-runner", "metadata": {"parent_sid": sid},
                     "name": "Index sample notes" if sid == "sample" else "Other work", "status": "running",
                     "updated_at": 100, "progress": 40} for sid in ("sample", "working")]
            if path == ["tasks"] and query == {"type": ["bg-runner"], "archived": ["hide"], "limit": ["500"]}:
                return self.reply(200, {"tasks": rows})
            if len(path) == 2:
                return self.reply(200, next((row for row in rows if row["id"] == path[1]), {}))
            if path == ["tasks", "job-sample", "logs"] and query == {"tail": ["100"]}:
                return self.reply(200, {"logs": [{"id": 1, "level": "info", "content": "Indexed two notes", "ts": 101}]})
            return self.reply(404, {})
        if path == ["claudes"]:
            return self.reply(200, {"sessions": [chat.state() for chat in chats.values()]})
        if path in (["claudes", "runners", "sdk"], ["claudes", "runners", "codex"]):
            return self.reply(200, {"id": path[-1], "transport": "headless-ndjson",
                "metadata": {"skill_command_prefix": "$" if instance == "/blue" else "/"}, "features":
                {key: {"status": "native"} for key in (("compact", "model_set", "context_usage", "tasks", "server_info", "interrupt") if path[-1] == "sdk" else ("model_set",))}})
        catalog_session = chats.get(query.get("sid", [""])[0])
        if catalog_session and path == ["claudes", "runner-models", catalog_session.runner]:
            return self.reply(200, {"configured_default": "orbit", "supports_1m": catalog_session.runner == "sdk", "providers": [
                {"id": "test", "name": "Test", "models": [{"model": "orbit", "label": "Orbit"},
                                                        {"model": "harbor", "label": "Harbor"}]}]})
        if len(path) < 2 or path[0] != "claudes" or path[1] not in chats:
            return self.reply(404, {})
        chat = chats[path[1]]
        action = "/".join(path[2:])
        if action == "jsonl-stream":
            return self.stream(chat)
        with chat.condition:
            if action == "":
                value = chat.state()
            elif action == "messages":
                if query.get("before") == ["archive"]:
                    value = {"messages": [chat.archive], "has_more": False}
                else:
                    value = {"messages": chat.turns, "has_more": True, "oldest_ts": "archive"}
            elif action == "cost-tokens":
                value = {"total_tokens": 100, "input_tokens": 60, "output_tokens": 20,
                         "cache_read_input_tokens": 18, "cache_creation_input_tokens": 2,
                         "cache_hit_pct": 22.5, "cost_usd": 0.12, "by_model": {"orbit": {"cost_usd": 0.12}}}
            elif action == "sdk/context-usage":
                value = {"ok": True, "data": {"totalTokens": chat.used, "maxTokens": 1000}}
            elif action == "sdk/server-info":
                value = {"ok": True, "data": {"commands": [{"name": "inspect", "aliases": ["peek"],
                         "description": "Inspect a sample", "input": {"hint": "topic"}}, {"name": "clear"}]}}
            elif action == "pins":
                value = {"pins": list(chat.pins.values())}
            elif action == "subagents" and query == {"include_done": ["true"], "limit": ["80"]}:
                title = "Blue worker" if instance == "/blue" else "Review draft"
                value = {"subagents": [{"id": 7, "parent_sid": chat.sid, "title": title, "status": "completed",
                                        "runner": "sdk", "final_summary": "Two notes reviewed"},
                                       {"id": 8, "parent_sid": "unrelated", "title": "Foreign worker", "status": "running"}]}
            elif action == "sdk/tasks":
                value = {"ok": True, "tasks": [{"task_id": "note-check", "description": "Check note links",
                                                 "task_type": "monitor", "status": "running", "output_file": "sample.out",
                                                 "usage": {"tool_uses": 3}}] if chat.sid == "sample" else []}
            elif action == "sdk/tasks/note-check/output" and chat.sid == "sample":
                value = {"ok": True, "task_id": "note-check", "content": "Both links resolved.", "truncated": True}
            elif action == "sdk/tasks/mismatch/output":
                value = {"ok": True, "task_id": "different", "content": "Wrong task", "truncated": False}
            else:
                return self.reply(404, {})
            self.reply(200, value)

    def stream(self, chat):
        with chat.condition:
            cursor = len(chat.frames)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def send(frame):
            self.wfile.write(b"data: " + json.dumps(frame).encode() + b"\n\n")

        try:
            self.wfile.write(b": connected\n\n")
            send({"type": "jsonl", "events": [chat.turn("assistant", "Live channel ready")]})
            if chat.replying:
                send({"type": "sdk_busy", "busy": True})
            self.wfile.flush()
            while True:
                with chat.condition:
                    chat.condition.wait_for(lambda: len(chat.frames) > cursor, timeout=1)
                    frames = chat.frames[cursor:]
                    cursor += len(frames)
                if not frames:
                    self.wfile.write(b": heartbeat\n\n")
                for frame in frames:
                    send(frame)
                self.wfile.flush()
        except OSError:
            pass

    def write_chat(self):
        chats, path, _, instance = self.route()
        token = "simulator-blue" if instance == "/blue" else "simulator-only"
        if self.headers.get("Authorization") != "Bearer " + token:
            return self.reply(403, {})
        if len(path) < 2 or path[0] != "claudes" or path[1] not in chats:
            return self.reply(404, {})
        chat = chats[path[1]]
        if self.command == "DELETE" and len(path) == 4 and path[2] == "pins":
            with chat.condition:
                chat.pins.pop(path[3], None)
            return self.reply(200, {"ok": True})
        length = int(self.headers.get("Content-Length", 0))
        if not 0 < length <= 8192:
            return self.reply(400, {})
        body = self.rfile.read(length)
        if self.command == "POST" and path[2:] == ["upload-image"]:
            header = ("Content-Type: " + self.headers["Content-Type"] + "\r\n\r\n").encode()
            parts = list(BytesParser(policy=default).parsebytes(header + body).iter_parts())
            if len(parts) != 1 or parts[0].get_param("name", header="content-disposition") != "file":
                return self.reply(400, {})
            if parts[0].get_payload(decode=True) != b"two synthetic notes" or parts[0].get_filename() != "notes.txt":
                return self.reply(400, {})
            return self.reply(200, {"path": "./uploads/test-notes.txt", "size": len(b"two synthetic notes")})
        payload = json.loads(body)
        with chat.condition:
            if self.command == "POST" and path[2:] == ["pins"]:
                chat.pins[payload["uuid"]] = payload
                return self.reply(201, {"ok": True})
            if self.command == "POST" and path[2:] == ["interrupt"]:
                chat.replying = False
                chat.frames.append({"type": "sdk_busy", "busy": False})
                chat.condition.notify_all()
                return self.reply(200, {"ok": True, "runner": chat.runner})
            if chat.replying:
                return self.reply(409, {})
            if self.command == "PATCH" and path[2:] == [] and not chat.running:
                chat.model = payload["model"]
                return self.reply(200, chat.state())
            if self.command != "POST" or not chat.running:
                return self.reply(400, {})
            if path[2:] == ["sdk", "set-model"]:
                chat.model = payload["model"]
            elif path[2:] == ["sdk", "message"]:
                chat.receive(payload["text"])
            else:
                return self.reply(404, {})
        self.reply(200, {"ok": True})

    do_POST = write_chat
    do_PATCH = write_chat
    do_DELETE = write_chat


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("certificate")
    parser.add_argument("key")
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", 18443), Handler)
    server.instances = {}
    server.store_lock = threading.Lock()
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.certificate, args.key)
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
