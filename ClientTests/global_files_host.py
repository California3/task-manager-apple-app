"""Authenticated synthetic global Files fixture. No upstream service."""
from email.parser import BytesParser
from email.policy import default
import hashlib
import json
import re
import ssl
import sys
import threading
from urllib.parse import parse_qs, unquote, urlsplit
from chat_host import Handler, ThreadingHTTPServer

BODIES = {"table-fixture": b'City,Measure\r\n"Beijing, CN",42\r\n',
          "tab-fixture": b'Name\tScore\nTest row\t61\n',
          "archive-fixture": b'synthetic zip not extracted',
          "python-fixture": b'# Synthetic file preview\ndef sample_total(a, b):\n    return a + b\n'}
ROWS = {}
for id, name, ctype, source, task in [
    ("table-fixture", "Metrics.csv", "text/csv", "Fixture Lab", "task-100"),
    ("tab-fixture", "Scores.tsv", "text/tab-separated-values", "Fixture Other", "task-200"),
    ("archive-fixture", "Archive.zip", "application/zip", "Fixture Lab", None),
    ("python-fixture", "sample_report.py", "text/x-python", "Fixture Lab", None),
]:
    ROWS[id] = dict(id=id, filename=name, content_type=ctype, source=source, task_id=task,
                    size=len(BODIES[id]), description="Synthetic file", sha256="f" * 64, uploaded_at=1)


CHUNK = 1024 * 1024
UPLOAD_DATA = b"x" * CHUNK + b"y" * CHUNK + b"last"
UPLOAD_ID = "00000000-0000-4000-8000-000000000225"
UPLOAD_STATE = {}



class FilesHandler(Handler):
    def files_route(self):
        url = urlsplit(self.path)
        head, sep, suffix = url.path.partition("/api/files")
        if not sep or (suffix and not suffix.startswith("/")):
            return None, {}
        return [unquote(s) for s in suffix.split("/") if s], parse_qs(url.query)

    def authorized(self):
        if self.headers.get("Authorization") != "Bearer simulator-only":
            self.reply(401, {})
            return False
        return True

    def log_message(self, fmt, *args):
        print(fmt % args, flush=True)

    @staticmethod
    def reference_targets():
        return [
            dict(id="paused-file-chat", title="Paused file chat", runner="sdk", locked=False, running=False),
            dict(id="locked-file-chat", title="Locked file chat", runner="sdk", locked=True, running=False),
            dict(id="agents:remote", title="Remote file chat", runner="sdk", locked=False, running=False),
        ]

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path.endswith("/api/claudes") and "test-00000000-0000-4000-8000-000000000251" in url.path:
            if not self.authorized():
                return
            return self.reply(200, {"sessions": self.reference_targets()})
        if url.path.endswith("/api/claudes/paused-file-chat"):
            if not self.authorized():
                return
            return self.reply(200, self.reference_targets()[0])
        path, query = self.files_route()
        if path is None:
            return super().do_GET()
        if not self.authorized():
            return
        if not path:
            rows = sorted(ROWS.values(), key=lambda row: row["id"] != "python-fixture")
            q = query.get("q", [""])[0].casefold()
            for key in ("source", "task_id"):
                if key in query:
                    rows = [r for r in rows if r.get(key) == query[key][0]]
            rows = [r for r in rows if q in r["filename"].casefold()]
            return self.reply(200, dict(files=rows, facets=dict(
                sources=sorted(set(r["source"] for r in ROWS.values() if r.get("source"))),
                total_count=len(ROWS), total_size=sum(r["size"] for r in ROWS.values()))))
        if path == ["upload", UPLOAD_ID]:
            return self.reply(200, self.upload_status()) if UPLOAD_STATE else self.reply(404, {})
        if path[0] not in ROWS:
            return self.reply(404, {})
        if len(path) == 1:
            return self.reply(200, ROWS[path[0]])
        if path[1] == "archive" and path[0] == "archive-fixture" and query == {"limit": ["800"]}:
            return self.reply(200, dict(kind="zip", members=[dict(path="nested/synthetic.txt", is_dir=False, size=12)]))
        if path[1] not in ("download", "preview"):
            return self.reply(404, {})
        body = BODIES[path[0]]
        range_header = self.headers.get("Range")
        if range_header and (path[1] != "download" or range_header != "bytes=0-1048576"):
            return self.reply(400, {})
        if self.server.upload_ui and path[0] == "upload-ui-source" and range_header:
            total = len(body)
            body = body[:8192 if self.server.long_preview else 32]
        else:
            total = len(body)
        self.send_response(206 if range_header else 200)
        if range_header:
            self.send_header("Content-Range", f"bytes 0-{len(body) - 1}/{total}")
        self.send_header("Content-Type", ROWS[path[0]]["content_type"])
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        url = urlsplit(self.path)
        if "test-00000000-0000-4000-8000-000000000251" in url.path and "/api/claudes/" in url.path:
            if not self.authorized():
                return
            if not url.path.endswith("/api/claudes/paused-file-chat/seed-file"):
                return self.reply(403, {})
            obj = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            body = json.loads(obj.get("content", "{}"))
            name = obj.get("filename", "")
            expected = "http://" + self.headers["Host"] + url.path.split("/api/claudes/")[0] + "/api/files/python-fixture/download"
            if not re.fullmatch(r"task-manager-file-[0-9a-f-]{36}\.json", name) or obj.get("unique") is not True or body != {
                "filename": "sample_report.py", "fileID": "python-fixture",
                "size": len(BODIES["python-fixture"]), "downloadURL": expected,
            }:
                return self.reply(400, {})
            return self.reply(200, {"path": "/fixture/" + name, "filename": name})
        path, query = self.files_route()
        if path is None:
            return super().do_POST()
        if not self.authorized():
            return
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if path and path[0] == "upload":
            return self.resumable_post(path, raw)
        content_type = self.headers.get("Content-Type", "")
        data = BytesParser(policy=default).parsebytes(
            f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode() + raw)
        items = {part.get_param("name", header="Content-Disposition"): part for part in data.iter_parts()}
        if path or not items or "file" not in items:
            return self.reply(400, {})
        file = items["file"]
        payload = file.get_payload(decode=True)
        if file.get_filename() != "synthetic.txt" or payload != b"fixture upload bytes\n":
            return self.reply(400, {})
        row = dict(id="upload-fixture", filename=file.get_filename(), size=len(payload), uploaded_at=2,
                   description=items["description"].get_content(), source=items["source"].get_content(),
                   task_id=items["task_id"].get_content(), content_type=file.get_content_type())
        ROWS[row["id"]] = row
        BODIES[row["id"]] = payload
        return self.reply(201, row)

    def upload_status(self):
        return dict(UPLOAD_STATE["identity"], id=UPLOAD_ID, expected_size=len(UPLOAD_DATA),
                    received_size=UPLOAD_STATE["offset"], offset=UPLOAD_STATE["offset"])

    def resumable_post(self, path, raw):
        if path == ["upload", "init"]:
            expected = dict(sha256=hashlib.sha256(UPLOAD_DATA).hexdigest(), size=len(UPLOAD_DATA),
                            filename="resumable.txt", content_type="text/plain", description="Synthetic",
                            source="Fixture", task_id="test-task")
            if self.server.upload_ui:
                expected.update(filename=self.server.upload_ui_name, description="", source="")
                expected.pop("task_id")
            if json.loads(raw) != expected:
                return self.reply(400, {})
            if UPLOAD_STATE.get("done"):
                return self.reply(200, {"status": "instant", "file": UPLOAD_STATE["file"]})
            if UPLOAD_STATE:
                return self.reply(200, {"status": "resume", "upload": self.upload_status()})
            UPLOAD_STATE.update(identity=expected, offset=0)
            return self.reply(200, {"status": "new", "upload": self.upload_status()})
        if path == ["upload", UPLOAD_ID, "finalize"] and UPLOAD_STATE.get("offset") == len(UPLOAD_DATA):
            if UPLOAD_STATE.get("done"):
                return self.reply(409, {})
            UPLOAD_STATE.update(done=True, file=dict(UPLOAD_STATE["identity"], id="dedup-fixture"))
            if self.server.upload_ui:
                ROWS["dedup-fixture"] = dict(UPLOAD_STATE["file"], uploaded_at=2)
                BODIES["dedup-fixture"] = UPLOAD_DATA
            return self.reply(200, {"status": "finalized", "verified": True, "file": UPLOAD_STATE["file"]})
        return self.reply(400, {})

    def do_PATCH(self):
        path, _ = self.files_route()
        if not self.authorized():
            return
        if path != ["upload", UPLOAD_ID] or not UPLOAD_STATE or UPLOAD_STATE.get("done"):
            return self.reply(404, {})
        range_value = self.headers.get("Content-Range", "")
        match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", range_value)
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if not match:
            return self.reply(400, {})
        start, end, size = map(int, match.groups())
        if (start != UPLOAD_STATE["offset"] or end + 1 != min(size, start + CHUNK)
                or size != len(UPLOAD_DATA) or raw != UPLOAD_DATA[start:end + 1]):
            return self.reply(422, {})
        if self.server.upload_ui:
            print("UI upload range", start, end, flush=True)
        if start == CHUNK and not UPLOAD_STATE.get("interrupted"):
            UPLOAD_STATE["interrupted"] = True
            return self.reply(503, {})
        UPLOAD_STATE["offset"] = end + 1
        if start == 0:
            return self.reply(409, {"detail": {"error": "offset_mismatch", "offset": end + 1}})
        return self.reply(200, self.upload_status())

    def do_DELETE(self):
        path, query = self.files_route()
        if not self.authorized():
            return
        if path and len(path) == 1 and path[0] in {"archive-fixture", "upload-fixture"} and path[0] in ROWS:
            del ROWS[path[0]]
            del BODIES[path[0]]
            return self.reply(200, {"deleted": path[0], "blob_deleted": True})
        return self.reply(403, {})


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("certificate", nargs="?")
    parser.add_argument("key", nargs="?")
    parser.add_argument("--port", type=int, default=18522)
    parser.add_argument("--upload-ui", action="store_true")
    parser.add_argument("--upload-ui-name", help="name of an already staged synthetic picker file")
    parser.add_argument("--long-preview", action="store_true")
    args = parser.parse_args()
    if bool(args.certificate) != bool(args.key):
        parser.error("certificate and key must be supplied together")
    server = ThreadingHTTPServer(("127.0.0.1", args.port), FilesHandler)
    server.upload_ui = args.upload_ui
    server.long_preview = args.long_preview
    if args.upload_ui:
        import uuid
        name = args.upload_ui_name or ("tm-ui-resumable-" + uuid.uuid4().hex[:6] + ".txt")
        server.upload_ui_name = name
        BODIES["upload-ui-source"] = UPLOAD_DATA
        ROWS["upload-ui-source"] = dict(id="upload-ui-source", filename=name, size=len(UPLOAD_DATA),
                      content_type="text/plain", description="Synthetic picker source",
                      sha256=hashlib.sha256(UPLOAD_DATA).hexdigest(), uploaded_at=1)
    server.instances = {}
    server.store_lock = threading.Lock()
    if args.certificate:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(args.certificate, args.key)
        server.socket = ctx.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
