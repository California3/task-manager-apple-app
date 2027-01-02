"""Isolated Wiki test peer. Never connects to a remote service."""
import json
import ssl
import sys
import time
from urllib.parse import parse_qs, urlsplit
from email import policy
from email.parser import BytesParser
from chat_host import Handler, ThreadingHTTPServer


QUEUE_FIXTURE = "test-00000000-0000-4000-8000-000000000096"
RETRY_FIXTURE = "test-00000000-0000-4000-8000-000000000097"
QUEUE_ID = "0b6920a7-514b-434e-99df-7aefcdc7c142"
LINK_FIXTURE = "test-00000000-0000-4000-8000-000000000095"
LINK_ID = "cbc131a9-bdab-43c8-8df0-671fa4ef7796"
FILE_FIXTURE = "test-00000000-0000-4000-8000-000000000094"
FILE_ID = "9a80a1c9-80e9-41bb-87c4-9494a00dab4b"
RETRY_ID = "d6c2ac94-d7f1-4e47-8fd0-49ca00122795"


class WikiHandler(Handler):
    def log_message(self, fmt, *args):
        print(fmt % args, flush=True)

    pages = {"fixture-wiki": {"id": "fixture-wiki", "title": "Fixture Wiki",
             "content": "## Native Markdown\nSynthetic evidence", "tags": ["demo"], "updated_at": 1},
             "stress-table": {"id": "stress-table", "title": "Large table stress",
             "content": "## Stress table\n\n" + "| header " * 48 + "|\n" +
                        "| --- " * 48 + "|\n" + "".join(
                            ("| 中文 long cell %04d " % k) * 48 + "|\n" for k in range(480)),
             "tags": ["stress"], "updated_at": 1}}
    config = {"search_strategy": "multi", "dream_enabled": "0"}

    def do_GET(self):
        url = urlsplit(self.path)
        if "/api/wiki/" not in url.path:
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        resource = url.path.split("/api/wiki/", 1)[1]
        if "/test-00000000-0000-4000-8000-000000000099/" in url.path and resource in ("pages", "pages/fixture-wiki", "config"):
            time.sleep(5)
        params = parse_qs(url.query)
        if "/test-00000000-0000-4000-8000-000000000098/" in url.path and resource in ("inputs", "inputs/input-follow"):
            item = {"id": "input-follow", "title": "Follow an existing input", "kind": "paste",
                    "status": "pending", "created_at": 1760000000}
            if resource == "inputs":
                return self.reply(200, {"rows": [item], "counts": {"pending": 1}})
            with self.server.store_lock:
                hits = self.server.instances.get(url.path, 0) + 1
                self.server.instances[url.path] = hits
            if hits == 2:
                item["status"] = "processing"
            if hits >= 3:
                item.update(status="done", processed_at=1760000020,
                            page={"id": "fixture-wiki", "title": "Fixture Wiki", "deleted": False})
            return self.reply(200, item)
        for key, item_id in [(QUEUE_FIXTURE, QUEUE_ID), (LINK_FIXTURE, LINK_ID), (FILE_FIXTURE, FILE_ID)]:
            if f"/{key}/" not in url.path or resource not in ("inputs", f"inputs/{item_id}"):
                continue
            with self.server.store_lock:
                item = self.server.instances.get(key)
            if resource != "inputs":
                return self.reply(200, item) if item else self.reply(404, {})
            visible = item and params.get("status", ["pending"]) == ["pending"]
            return self.reply(200, {"rows": [item] if visible else [],
                                    "counts": {"pending": int(bool(item))}})
        if f"/{RETRY_FIXTURE}/" in url.path and resource in ("inputs", f"inputs/{RETRY_ID}"):
            with self.server.store_lock:
                requeued = self.server.instances.get(RETRY_FIXTURE, False)
                if not requeued and resource != "inputs":
                    self.server.instances["wiki-failed-detail-reads"] = \
                        self.server.instances.get("wiki-failed-detail-reads", 0) + 1
            status = "pending" if requeued else "failed"
            item = {"id": RETRY_ID, "title": "Failed source fixture", "kind": "paste",
                    "status": status, "created_at": 1760000000}
            if not requeued:
                item["processed_at"] = 1760000020
            if resource != "inputs":
                return self.reply(200, item)
            return self.reply(200, {"rows": [item] if params.get("status", [status]) == [status] else [],
                                    "counts": {status: 1}})
        if resource in ("inputs", "inputs/input-tested"):
            item = {"id": "input-tested", "title": "Release notes input", "kind": "paste",
                    "status": "done", "created_at": 1760000000, "processed_at": 1760000020,
                    "raw_content": "PRIVATE_FIXTURE_PAYLOAD", "sender_ip": "198.51.100.5",
                    "page_id": "fixture-wiki"}
            if resource == "inputs/input-tested":
                return self.reply(200, dict(item, page={
                    "id": "fixture-wiki", "title": "Fixture Wiki", "deleted": False}))
            if params.get("limit") != ["20"] or params.get("offset") != ["0"]:
                return self.reply(400, {})
            return self.reply(200, {"rows": [item] if params.get("status", ["done"]) == ["done"] else [],
                                    "counts": {"done": 1, "processing": 2}})
        if resource == "pages":
            rows = [{k: v for k, v in row.items() if k != "content"} for row in self.pages.values()]
            if "/test-00000000-0000-4000-8000-000000000411/" in url.path:
                rows.extend({"id": f"canvas-fixture-{i}", "title": f"Synthetic Wiki page {i:02d}",
                             "summary": "Scrollable fixture content", "tags": ["demo"], "updated_at": 1}
                            for i in range(60))
            return self.reply(200, {"rows": rows, "all_tags": [{"tag": "demo", "count": 1}]})
        if resource == "search":
            rows = [{"page": row} for row in self.pages.values()
                    if params.get("q", [""])[0].casefold() in row["title"].casefold()]
            return self.reply(200, {"rows": rows})
        if resource == "config":
            return self.reply(200, {"config": self.config})
        row = self.pages.get(resource.removeprefix("pages/"))
        return self.reply(200, {"page": row}) if row else self.reply(404, {})

    def do_POST(self):
        path = urlsplit(self.path).path
        for key, item_id, kind, title, expected in [
            (QUEUE_FIXTURE, QUEUE_ID, "paste", "Example input",
             {"kind": "paste", "title": "Example input", "raw_content": "# Local fixture"}),
            (LINK_FIXTURE, LINK_ID, "link", "Example link",
             {"kind": "link", "title": "Example link", "raw_content": "https://example.com/docs",
              "source_meta": {"url": "https://example.com/docs"}}),
            (FILE_FIXTURE, FILE_ID, "md_file", "Example file", None),
        ]:
            suffix = "/api/wiki/inputs" if expected else "/api/wiki/inputs/upload"
            if f"/{key}/" not in path or not path.endswith(suffix):
                continue
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            body = self.rfile.read(int(self.headers["Content-Length"]))
            if expected is None:
                header = self.headers.get("Content-Type", "").encode("ascii")
                request = BytesParser(policy=policy.default).parsebytes(
                    b"Content-Type: " + header + b"\r\n\r\n" + body)
                parts = {p.get_param("name", header="content-disposition"): p for p in request.iter_parts()}
                actual = {k: (part.get_filename(), part.get_content_type(), part.get_payload(decode=True))
                          for k, part in parts.items()}
                if actual != {"title": (None, "text/plain", b"Example file"),
                              "file": ("guide.md", "text/markdown", b"# Example guide\n")}:
                    return self.reply(400, {})
            elif json.loads(body) != expected:
                return self.reply(400, {})
            with self.server.store_lock:
                if key in self.server.instances:
                    return self.reply(409, {})
                self.server.instances[key] = {"id": item_id, "title": title, "kind": kind,
                    "status": "pending", "created_at": 1760000000}
            return self.reply(202, {"id": item_id, "status": "pending"})
        if f"/{RETRY_FIXTURE}/" in path and path.endswith(f"/api/wiki/inputs/{RETRY_ID}/retry"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            with self.server.store_lock:
                if self.server.instances.get("wiki-failed-detail-reads", 0) < 2:
                    return self.reply(412, {})
                if self.server.instances.get(RETRY_FIXTURE):
                    return self.reply(409, {})
                self.server.instances[RETRY_FIXTURE] = True
            return self.reply(200, {"id": RETRY_ID, "title": "Failed source fixture",
                                   "kind": "paste", "status": "pending", "created_at": 1760000000})
        if self.path.endswith("/api/wiki/query"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            obj = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if obj != {"question": "Where is the evidence?", "history": []}:
                return self.reply(400, {})
            return self.reply(200, {
                "answer": "The fixture documents the answer [S1].", "model": "Fixture model",
                "sources": [{"source_id": "S1", "page_id": "fixture-wiki", "page_title": "Fixture Wiki",
                             "heading": "Native Markdown", "anchor": "native-markdown", "snippet": "Synthetic source"},
                            {"source_id": "S2", "page_id": "stress-table", "page_title": "Not cited",
                             "heading": "Not cited", "snippet": ""}]})
        if not self.path.endswith("/api/wiki/pages"):
            return super().do_POST()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        obj = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        pid = obj.get("id", obj["title"].lower().replace(" ", "-"))
        if pid in self.pages and obj["mode"] == "create_only":
            return self.reply(409, {})
        if obj["mode"] != ("upsert" if pid in self.pages else "create_only"):
            return self.reply(400, {})
        if pid == "fixture-wiki" and obj != {
                "id": pid, "title": "Fixture Wiki", "content": "Edited Wiki fixture text\n\n## Native Markdown\nSynthetic evidence", "mode": "upsert"}:
            return self.reply(400, {})
        row = dict(self.pages.get(pid, {}), id=pid, title=obj["title"], content=obj["content"], updated_at=2)
        self.pages[pid] = row
        return self.reply(200, {"page": row})

    def do_PATCH(self):
        if not self.path.endswith("/api/wiki/config"):
            return super().do_PATCH()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        obj = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if obj != {"dream_enabled": "1"}:
            return self.reply(400, {})
        self.config.update(obj)
        return self.reply(200, {"config": self.config})


if __name__ == "__main__":
    import threading
    server = ThreadingHTTPServer(("127.0.0.1", 18446), WikiHandler)
    server.instances = {}
    server.store_lock = threading.Lock()
    if sys.argv[1:] != ["--http"]:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(*sys.argv[1:3])
        server.socket = ctx.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
