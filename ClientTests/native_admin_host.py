"""Loopback fixture for native Executors and Plugins. Never use with real data."""
import argparse
import base64
import json
import hashlib
import struct
import ssl
import threading
import time
from http.server import ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
from chat_host import Handler


class AdminHandler(Handler):
    def admin(self):
        _, _, path = urlsplit(self.path).path.partition("/api/")
        p = path.split("/")
        if self.command == "GET" and p == ["claudes", "notify", "log"]:
            if parse_qs(urlsplit(self.path).query) != {"hours": ["12"]}:
                return self.reply(400, {})
            timestamp = time.time()
            return self.reply(200, {"events": [
                {"id": 441, "ts": timestamp - 60, "event": "task_done",
                 "heading": "Bark fixture", "body": "Bark-only message", "bark": 1, "webhook": 0},
                {"id": 442, "ts": timestamp - 120, "event": "task_done",
                 "heading": "Webhook fixture", "body": "Webhook-only message", "bark": 0, "webhook": 1},
                {"id": 443, "ts": timestamp - 180, "event": "waiting_user",
                 "heading": "Local fixture", "body": "Logged without sends"},
            ]})

        if p == ["claudes", "notify", "sources"] and getattr(self.server, "notification_source_fixture", False):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            if self.command == "GET":
                with self.server.store_lock:
                    self.server.notification_source_reads += 1
                    values = dict(self.server.notification_source_values)
                return self.reply(200, values)
            if self.command == "PATCH":
                try:
                    value = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
                except (ValueError, TypeError):
                    return self.reply(400, {})
                with self.server.store_lock:
                    if self.server.notification_source_reads < 2 or self.server.notification_source_writes:
                        return self.reply(409, {})
                    if value != {"awaiting": False} or type(value.get("awaiting")) is not bool:
                        return self.reply(422, {})
                    self.server.notification_source_writes += 1
                    self.server.notification_source_values.update(value)
                    latest = dict(self.server.notification_source_values)
                print("Notification settings verified single-field PATCH", flush=True)
                return self.reply(200, latest)
            return self.reply(405, {})

        executor = {"id": "fixture-executor", "name": "Fixture executor", "kind": "remote",
                    "online": True, "hostname": "fixture-host", "client_version": "2.1"}
        run = {"id": "fixture-run", "cmd": "Synthetic audit entry", "status": "done", "exit_code": 0}
        if self.server.live_executor and self.server.executor_log_calls < 3:
            run.update(status="running", exit_code=None)
        if self.command == "GET" and p == ["executors", "lock"]:
            return self.reply(200, {"locked": True})
        if self.command == "POST" and p == ["executors", "unlock"]:
            data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            valid = data == {"password": "fixture-password"}
            return self.reply(200 if valid else 401, {"token": "test-tab-only"} if valid else {})
        if getattr(self.server, "executor_management_fixture", False) and p == ["local", "exec", "ws"] and self.command == "GET":
            return self.synthetic_local_socket()
        if p[0] in ("executors", "exec_runs", "executor_commands"):
            if self.headers.get("X-Tab-Token") != "test-tab-only":
                return self.reply(401, {})
            if getattr(self.server, "executor_management_fixture", False):
                return self.executor_management(p)
            if self.command != "GET":
                return self.reply(405, {})
            if p == ["executors"]:
                return self.reply(200, {"executors": [executor]})
            if p == ["executors", executor["id"]]:
                return self.reply(200, executor)
            if p == ["executors", executor["id"], "runs"]:
                return self.reply(200, {"runs": [run]})
            if p == ["executors", executor["id"], "commands"]:
                return self.reply(200, {"commands": []})
            if p == ["exec_runs", run["id"]]:
                return self.reply(200, run)
            if p == ["exec_runs", run["id"], "log"]:
                payload = b"Verified fixture run output"
                headers = {}
                if self.server.live_executor:
                    query = parse_qs(urlsplit(self.path).query)
                    addition = " · live line 日志".encode()
                    split = len(addition) - 2
                    chunks = (payload, addition[:split], addition[split:])
                    with self.server.store_lock:
                        index = self.server.executor_log_calls
                        if index >= len(chunks):
                            return self.reply(409, {})
                        start = sum(map(len, chunks[:index]))
                        expected = {"limit": ["65536"], **({"tail": ["65536"]} if index == 0 else {"offset": [str(start)]})}
                        print("Executor log read", query, flush=True)
                        if query != expected:
                            return self.reply(422, {})
                        payload = chunks[index]
                        self.server.executor_log_calls += 1
                    headers = {
                        "X-Exec-Run-Offset": str(start),
                        "X-Exec-Run-Next-Offset": str(start + len(payload)),
                        "X-Exec-Run-Total-Bytes": str(sum(map(len, chunks))),
                        "X-Exec-Run-Status": "done" if index == 2 else "running",
                        "X-Exec-Run-Eof": "1" if index == 2 else "0",
                    }
                self.send_response(200)
                for name, value in headers.items():
                    self.send_header(name, value)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
            return self.reply(404, {})
        if p[0] != "plugins":
            return False
        if self.command == "POST" and self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        if self.command == "POST" and p == ["plugins", "fixture-plugin", "start"]:
            self.server.plugin_running = True
        plugin = {"id": "fixture-plugin", "label": "Fixture plugin", "configured": True,
                  "running": self.server.plugin_running, "blurb": "Test-only status"}
        app = {"id": "fixture-app", "label": "Fixture app", "configured": True,
               "running": True, "has_http": True}
        builtin = {"id": "app:fixture", "label": "Fixture built-in", "builtin": True,
                   "has_http": True, "ui_url": "./fixture-start"}
        if self.command == "GET" and p == ["plugins"]:
            return self.reply(200, {"plugins": [plugin, app, builtin]})
        if self.command == "GET" and p == ["plugins", "fixture-app"]:
            return self.reply(200, app)
        if self.command == "GET" and p == ["plugins", "fixture-plugin"]:
            return self.reply(200, plugin)
        if self.command == "POST" and p == ["plugins", "fixture-plugin", "start"]:
            return self.reply(200, plugin)
        if self.command == "GET" and p == ["plugins", "fixture-plugin", "logs"]:
            return self.reply(200, {"content": "Verified fixture plugin output"})
        if self.command == "GET" and p == ["plugins", "fixture-plugin", "logs", "stream"]:
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            if self.headers.get("Accept") != "text/event-stream":
                return self.reply(406, {})
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            print("Plugin live opened", flush=True)
            try:
                for event in ({"type": "log", "text": "Verified fixture plugin output"},
                              {"type": "log", "text": " · live line 日志"}):
                    self.wfile.write(("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode())
                    self.wfile.flush()
                    time.sleep(0.2)
                for _ in range(45):
                    self.wfile.write(b'data: {"type":"heartbeat"}\n\n')
                    self.wfile.flush()
                    time.sleep(0.3)
            except (BrokenPipeError, ConnectionResetError):
                print("Plugin live client closed", flush=True)
            return
        if self.command == "GET" and p == ["plugins", "fixture-plugin", "config"]:
            return self.reply(200, {"config_fields": [{"key": "API_TOKEN", "label": "API token", "secret": True}],
                                    "values": {"API_TOKEN": "••••test"}})
        if self.command == "PUT" and p == ["plugins", "fixture-plugin", "config"]:
            return self.reply(409, {})  # UI fixture uses read-only masked config.
        return self.reply(404, {})

    def executor_management(self, p):
        # Synthetic data; never dispatch an actual command or read a host file.
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        instance = urlsplit(self.path).path.partition("/api/")[0]
        if self.command == "POST":
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            except (ValueError, TypeError):
                return self.reply(400, {})
        else:
            body = {}
        with self.server.store_lock:
            states = self.server.__dict__.setdefault("executor_management_states", {})
            if instance not in states:
                states[instance] = dict(executors={
                    "fixture-executor": dict(id="fixture-executor", name="Fixture executor", kind="remote",
                        online=True, hostname="fixture-host", created_at=1797000000),
                    "fixture-offline": dict(id="fixture-offline", name="Fixture unused offline", kind="remote",
                        online=False, hostname="fixture-offline-host", created_at=1797000001),
                    "fixture-history": dict(id="fixture-history", name="Fixture offline with history", kind="remote",
                        online=False, hostname="fixture-history-host", created_at=1797000002),
                    "local": dict(id="local", name="Fixture local host", kind="local", online=True,
                        hostname="fixture-local-host", created_at=0),
                }, runs={}, legacy={}, requests=[], preflights={}, stop_preflights={})
            state = states[instance]
            if p == ["executors"] and self.command == "GET":
                return self.reply(200, dict(executors=list(state["executors"].values())))
            if p == ["executors"] and self.command == "POST":
                if body != {"name": "Fixture registration"} or "register" in state["requests"]:
                    return self.reply(422, {})
                state["requests"].append("register")
                record = dict(id="11111111-1111-4111-8111-111111111111", name="Fixture registration",
                    kind="remote", online=False, created_at=1797000003)
                state["executors"][record["id"]] = record
                print("Executor register confirmed exactly once", flush=True)
                return self.reply(201, dict(id=record["id"], name=record["name"], created_at=record["created_at"],
                                           token="synthetic-executor-one-time-token"))
            if p[0] in ("exec_runs", "executor_commands") and len(p) == 2 and self.command == "GET":
                run = state["runs" if p[0] == "exec_runs" else "legacy"].get(p[1])
                if run:
                    state["stop_preflights"][p[1]] = state["stop_preflights"].get(p[1], 0) + 1
                return self.reply(200, run) if run else self.reply(404, {})
            if p[0] == "exec_runs" and len(p) == 3 and p[1] in state["runs"]:
                run = state["runs"][p[1]]
                if p[2] == "kill" and self.command == "POST":
                    if "stop " + p[1] in state["requests"] or state["stop_preflights"].get(p[1], 0) < 3:
                        return self.reply(409, {})
                    state["requests"].append("stop " + p[1])
                    run["status"] = "killed"
                    print("Executor managed stop verified exact run once, no actual process", flush=True)
                    return self.reply(200, dict(ok=True, id=p[1], status="killed"))
                if p[2] == "log" and self.command == "GET":
                    query = parse_qs(urlsplit(self.path).query)
                    payload = b"Earlier synthetic log\n" + b"A" * 66000 + b"\nVerified managed output"
                    limit = int(query.get("limit", [65536])[0]); total = len(payload)
                    start = max(0, total - int(query["tail"][0])) if "tail" in query else int(query.get("offset", [0])[0])
                    data = payload[start:start+limit]; end = start + len(data)
                    self.send_response(200)
                    for key, value in {"X-Exec-Run-Offset": str(start), "X-Exec-Run-Next-Offset": str(end),
                        "X-Exec-Run-Total-Bytes": str(total), "X-Exec-Run-Status": run["status"],
                        "X-Exec-Run-Eof": "1" if run["status"] == "killed" and end >= total else "0",
                        "Content-Type": "application/octet-stream", "Content-Length": str(len(data))}.items():
                        self.send_header(key, value)
                    self.end_headers(); self.wfile.write(data); return
            if p[0] != "executors" or len(p) < 2:
                return self.reply(404, {})
            eid = p[1]
            row = state["executors"].get(eid)
            if not row:
                return self.reply(404, {})
            if len(p) == 2 and self.command == "GET":
                state["preflights"][eid] = state["preflights"].get(eid, 0) + 1
                return self.reply(200, row)
            if len(p) == 2 and self.command == "DELETE":
                if eid != "fixture-offline" or state["preflights"].get(eid, 0) < 3 or "remove" in state["requests"]:
                    return self.reply(422, {})
                if not all(key in state["requests"] for key in ("runs check", "commands check")):
                    return self.reply(409, {})
                state["requests"].append("remove")
                del state["executors"][eid]
                print("Executor removal confirmed exact offline target and history preflight", flush=True)
                self.send_response(204)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if len(p) == 3 and p[2] in ("runs", "commands") and self.command == "GET":
                if eid == "fixture-offline" and parse_qs(urlsplit(self.path).query).get("limit") == ["1"]:
                    state["requests"].append(p[2] + " check")
                runs = list(state["runs" if p[2] == "runs" else "legacy"].values()) if eid == "fixture-executor" else []
                if eid == "fixture-history" and p[2] == "runs":
                    runs = [dict(id="history", cmd="Synthetic archived run", status="done")]
                return self.reply(200, {p[2]: runs})
            if p == ["executors", "fixture-executor", "run"] and self.command == "POST":
                valid = (body == dict(cmd="printf synthetic", mode="bg", timeout=300) or
                         body == dict(cmd="printf foreground ipad", mode="fg", timeout=120) or
                         body == dict(cmd="printf foreground", mode="fg", timeout=120, env={"FIXTURE": "synthetic"}))
                if not valid or "run " + body.get("mode", "") in state["requests"]:
                    return self.reply(422, {})
                if state["preflights"].get(eid,0) < 2:
                    return self.reply(409, {})
                state["requests"].append("run " + body["mode"])
                rid = "exec_" + ("1" if body["mode"] == "bg" else "2") * 32
                state["runs"][rid] = dict(id=rid, executor_id=eid, cmd=body["cmd"], mode=body["mode"], status="queued", created_at=1797000010)
                print("Executor managed run route/payload confirmed exactly once (no actual execution)", flush=True)
                return self.reply(202, dict(id=rid, status="queued"))
            if p == ["executors", "fixture-executor", "exec"] and self.command == "POST":
                if body != dict(cmd="printf legacy", timeout=300) or "legacy" in state["requests"]:
                    return self.reply(422, {})
                if state["preflights"].get(eid, 0) < 2:
                    return self.reply(409, {})
                state["requests"].append("legacy")
                rid = "22222222-2222-4222-8222-222222222222"
                state["legacy"][rid] = dict(id=rid, executor_id=eid, cmd=body["cmd"], status="done", exit_code=0, stdout="Verified legacy synthetic output", started_at=1797000011)
                print("Executor legacy run verified exact route/payload once, no process", flush=True)
                return self.reply(202, dict(id=rid, executor_id=eid, status="queued"))
            if eid == "fixture-executor" and len(p) == 4 and p[2] == "fs" and self.command == "POST":
                payload = b"Verified synthetic remote text."
                meta = dict(size=len(payload), mtime=1797000004)
                def entry(name, **extra):
                    return dict(name=name, is_dir=False, is_link=False, size=0, mtime=0, mode=0) | extra
                if p[3] == "list" and body == dict(path="", limit=500):
                    return self.reply(200, dict(ok=True, path="/fixture", parent="/", truncated=False,
                        entries=[entry("docs", is_dir=True, mode=0o40755),
                                 entry("secret-link", is_link=True, mode=0o120777)]))
                if p[3] == "list" and body == dict(path="/fixture/docs", limit=500):
                    return self.reply(200, dict(ok=True, path="/fixture/docs", parent="/fixture", truncated=False,
                        entries=[entry("remote.txt", **meta, mode=0o100644)]))
                if p[3] == "list" and body == dict(path="/fixture", limit=500):
                    return self.reply(200, dict(ok=True, path="/fixture", parent="/", truncated=False,
                        entries=[entry("docs", is_dir=True, mode=0o40755)]))
                if p[3] == "stat" and body == dict(path="/fixture/docs/remote.txt"):
                    state["requests"].append("stat")
                    return self.reply(200, dict(ok=True, exists=True, path=body["path"], is_file=True,
                                                is_link=False, mode=0o100644, **meta))
                if p[3] == "read" and body == dict(path="/fixture/docs/remote.txt", offset=0, limit=65536, encoding="base64"):
                    if "stat" not in state["requests"]:
                        return self.reply(409, {})
                    print("Executor bounded synthetic file preview verified", flush=True)
                    return self.reply(200, dict(ok=True, path=body["path"], offset=0, bytes=len(payload),
                        eof=True, encoding="base64", content=base64.b64encode(payload).decode(), **meta))
            return self.reply(404, {})

    def synthetic_local_socket(self):
        # Strict loopback synthetic WebSocket; no actual shell is spawned.
        query = parse_qs(urlsplit(self.path).query)
        key = self.headers.get("Sec-WebSocket-Key", "")
        try:
            if len(base64.b64decode(key, validate=True)) != 16:
                raise ValueError("bad key")
        except ValueError:
            return self.reply(400, {})
        if (self.headers.get("Authorization") != "Bearer simulator-only" or query != {"token": ["test-tab-only"]} or
            self.headers.get("Upgrade", "").lower() != "websocket" or self.headers.get("Sec-WebSocket-Version") != "13"):
            return self.reply(401, {})
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        self.protocol_version = "HTTP/1.1"
        self.send_response(101); self.send_header("Upgrade", "websocket"); self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept); self.end_headers(); self.wfile.flush()
        self.close_connection = True
        self.connection.settimeout(5)
        def send(value):
            data = json.dumps(value, separators=(",", ":")).encode()
            assert len(data) < 126
            self.wfile.write(bytes((0x81, len(data))) + data); self.wfile.flush()
        send({"type": "ready"})
        head = self.rfile.read(2)
        if len(head) != 2 or head[0] != 129 or not head[1] & 128:
            return
        count = head[1] & 127
        if count == 126:
            count = struct.unpack("!H", self.rfile.read(2))[0]
        elif count == 127:
            return
        if count > 1024:
            return
        mask = self.rfile.read(4); data = self.rfile.read(count)
        try:
            frame = json.loads(bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
        except (ValueError, IndexError):
            return
        if frame != {"type": "exec", "cmd": "printf local fixture", "timeout": 300}:
            send({"type": "fatal", "message": "unexpected synthetic command"}); return
        print("Local executor WebSocket exact command confirmed, no actual process", flush=True)
        send({"type": "started", "pid": 101})
        send({"type": "stdout", "data": "Verified local fixture output"})
        send({"type": "stderr", "data": ""})
        send({"type": "exit", "code": 0, "status": "done"})

    def do_DELETE(self):
        if self.admin() is False:
            self.reply(404, {})

    def do_GET(self):
        if self.admin() is False:
            super().do_GET()

    def do_POST(self):
        if self.admin() is False:
            super().do_POST()

    def do_PATCH(self):
        if self.admin() is False:
            self.reply(404, {})

    def do_PUT(self):
        if self.admin() is False:
            self.reply(404, {})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("certificate", nargs="?")
    parser.add_argument("key", nargs="?")
    parser.add_argument("--http", action="store_true")
    parser.add_argument("--live-executor", action="store_true")
    parser.add_argument("--executor-management", action="store_true")
    parser.add_argument("--notification-sources", action="store_true")
    parser.add_argument("--port", type=int, default=18521)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), AdminHandler)
    server.instances = {}
    server.store_lock = threading.Lock()
    server.plugin_running = False
    server.live_executor = args.live_executor
    server.executor_management_fixture = args.executor_management
    server.executor_log_calls = 0
    server.notification_source_fixture = args.notification_sources
    server.notification_source_reads = 0
    server.notification_source_writes = 0
    server.notification_source_values = dict(awaiting=True, task_terminal=True, session_exit=False, webhook=True, probe=True)
    if not args.http:
        if not args.certificate or not args.key:
            parser.error("TLS fixture requires certificate and key")
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(args.certificate, args.key)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
