"""Loopback fixture for screenshots and opt-in isolated Skills archive tests."""
import json
import ssl
import sys
import threading
import time
from urllib.parse import urlsplit
from chat_host import ThreadingHTTPServer
from global_files_host import FilesHandler
from mail_host import MailHandler
from metrics_host import MetricsHandler
from native_admin_host import AdminHandler
from wiki_host import WikiHandler


class GalleryHandler(WikiHandler, FilesHandler, MetricsHandler, MailHandler, AdminHandler):
    def do_GET(self):
        path = urlsplit(self.path).path.partition("/api/")[2]
        if path == "settings/lock":
            return self.reply(200, {"locked": True, "pid": 227, "boot_time": time.time() - 7200,
                                    "default_in_use": False})
        if path == "skills/dist":
            skills = [
                {"name": "fixture-tools", "blurb": "Fiber and fixture utilities", "bundled": True,
                 "installed": True, "up_to_date": True, "path": "/fixture/skills/fixture-tools"},
                {"name": "fixture-backup", "blurb": "Backup helpers", "bundled": True,
                 "installed": False, "up_to_date": False}]
            if "--scroll-stress" in sys.argv:
                for index in range(32):
                    skills.append({"name": f"scroll-fixture-{index:02}", "bundled": True,
                                   "blurb": "Mixed height catalog metadata. " * (1 + index % 4),
                                   "installed": False, "up_to_date": False})
            return self.reply(200, {"bundle_available": True, "home": "/fixture/skills", "skills": skills})
        if path == "plugins-dist/status":
            return self.reply(200, {"platform": "darwin-arm64", "stage_enabled": True, "plugins": {
                "artifacts": {"installed": True, "local_version": "0.5.5", "remote_version": "0.5.5",
                              "meta": {"label": "Artifacts", "blurb": "Workspace document previews"}},
                "fixture-plugin": {"installed": True, "local_version": "1.0", "remote_version": "1.1",
                                   "has_update": True, "staged_ready": True}}})
        if path == "runtimes/status":
            return self.reply(200, {"platform": "darwin-arm64", "runtimes_packaged": True, "runtimes": {
                "codex": {"source": "system", "path": "/fixture/bin/codex", "on_path": True, "version": "0.154.0"},
                "pi": {"remote_version": "0.79.3",
                       "install": {"status": "running", "phase": "downloading", "progress_pct": 42}}}})
        if path == "update/clients":
            return self.reply(200, {"clients": [{"ip": "192.0.2.8", "port": 7729, "version": "3.8.2", "active": True}]})
        if path == "update/status":
            return self.reply(200, {
                "current_version": "3.8.2", "remote_version": "3.8.3", "platform": "macOS",
                "frozen": False, "client_enabled": True, "update_ready": False,
                "github_fallback": "fixture-org/fixture-updates",
                "source_cache": {"winner": "CENTRAL", "metadata_only": True, "expires_in": 180,
                                 "ranking": [{"source": "CENTRAL", "kbps": 240.5}]},
                "served_manifest": {"version": "3.8.3",
                    "release_info": {"version": "3.8.3", "notes": "Scenario updates for the workspace gallery."}}})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path.partition("/api/")[2]
        if path == "skills/share" and "--skills-share" in sys.argv:
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(403, {})
            try:
                payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            except (ValueError, TypeError):
                return self.reply(400, {})
            skill_id = "skills/fixture-tools/SKILL.md"
            if payload != {"id": skill_id}:
                return self.reply(422, {"error": "Wrong archive payload"})
            with self.server.store_lock:
                self.server.skill_share_calls += 1
                if self.server.skill_share_calls != 1:
                    return self.reply(409, {"error": "Archive request duplicated"})
            return self.reply(201, {
                "file": {"id": "fixture-archive", "filename": "fixture-tools.tar.gz", "size": 723,
                         "download_path": "https://untrusted.invalid/never-follow"},
                "skill": {"id": skill_id},
            })
        if path in ("executors/unlock", "mails/accounts/fixture/message", "mails/accounts/archive/message"):
            return super().do_POST()
        return self.reply(405, {"error": "Gallery is read-only"})

    def do_PUT(self):
        return self.reply(405, {})

    def do_PATCH(self):
        return self.reply(405, {})

    def do_DELETE(self):
        return self.reply(405, {})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 18472), GalleryHandler)
    server.instances = {}
    server.skill_share_calls = 0
    server.local_kv = {}
    server.store_lock = threading.Lock()
    server.plugin_running = True
    # The inherited loopback handlers use these local-only fixture fields.
    # The gallery still rejects writes except its existing read-style routes.
    server.live_executor = False
    server.executor_log_calls = 0
    server.created_rules = []
    server.fixture_scheme = "http" if "--http" in sys.argv else "https"
    server.extrema = False
    server.imported_sheets = []
    server.metric_rows = MetricsHandler.rows[:]
    server.long_preview = False
    server.upload_ui = False
    server.upload_ui_name = ""
    if "--http" not in sys.argv:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        cert, key = [arg for arg in sys.argv[1:] if not arg.startswith("--")]
        context.load_cert_chain(cert, key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
