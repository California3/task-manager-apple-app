"""Loopback fixture for native Executors and Plugins. Never use with real data."""
import argparse
import json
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
        if p[0] in ("executors", "exec_runs"):
            if self.headers.get("X-Tab-Token") != "test-tab-only":
                return self.reply(401, {})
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
    parser.add_argument("--notification-sources", action="store_true")
    parser.add_argument("--port", type=int, default=18521)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), AdminHandler)
    server.instances = {}
    server.store_lock = threading.Lock()
    server.plugin_running = False
    server.live_executor = args.live_executor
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
