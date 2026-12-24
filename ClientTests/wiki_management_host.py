"""Loopback-only, isolated Wiki history/restore/delete contract fixture."""
import argparse
import json
import threading
from urllib.parse import parse_qs, urlsplit
from wiki_host import WikiHandler, ThreadingHTTPServer

PAGE_ID = "fixture-history-page"
REVISION_ID = "history-first"
PAGE = {"id": PAGE_ID, "title": "Fixture history page", "content": "Current snapshot only", "summary": "Synthetic page",
        "tags": ["latest"], "deleted": False, "created_at": 1760000000, "updated_at": 1760000060}
REVISION = {"id": REVISION_ID, "page_id": PAGE_ID, "operation": "UPDATE", "prev_content": "Earlier before text",
            "new_content": "Earlier restored text", "prev_tags": ["before"], "new_tags": ["earlier"], "created_at": 1760000030}

class WikiManagementHandler(WikiHandler):
    def state_for(self, path):
        key = path.split("/api/", 1)[0]
        return self.server.wiki_states.setdefault(key, {"page": dict(PAGE), "revisions": [dict(REVISION)],
                                                        "deletes": 0, "restores": 0, "reads": 0})

    def do_GET(self):
        url = urlsplit(self.path)
        if "/api/wiki/" not in url.path and not url.path.endswith("/api/wiki-management-audit"):
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        with self.server.store_lock:
            state = self.state_for(url.path)
            page = state["page"]
            if url.path.endswith("/api/wiki-management-audit"):
                return self.reply(200, {"deletes": state["deletes"], "restores": state["restores"],
                                        "deleted": page["deleted"], "content": page["content"]})
            resource = url.path.split("/api/wiki/", 1)[1]
            params = parse_qs(url.query)
            if resource == "pages":
                include = params.get("include_deleted") == ["true"]
                if include and (params.get("fields") != ["meta"] or params.get("limit") != ["2000"]):
                    return self.reply(400, {})
                rows = [] if page["deleted"] and not include else [{k:v for k,v in page.items() if k != "content"}]
                return self.reply(200, {"rows": rows, "all_tags": []})
            if resource == "pages/" + PAGE_ID:
                state["reads"] += 1
                return self.reply(200, {"page": page})
            if resource == "pages/" + PAGE_ID + "/revisions":
                limit = int(params.get("limit", ["100"])[0])
                if limit not in (30, 100):
                    return self.reply(400, {})
                return self.reply(200, {"rows": state["revisions"][:limit]})
            if resource.startswith("pages/" + PAGE_ID + "/revisions/"):
                rid = resource.split("/")[-1]
                revision = next((r for r in state["revisions"] if r["id"] == rid), None)
                return self.reply(200, revision) if revision else self.reply(404, {})
        return self.reply(404, {})

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if "/api/wiki/" not in path:
            return super().do_DELETE()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        if not path.endswith("/api/wiki/pages/" + PAGE_ID):
            return self.reply(404, {})
        with self.server.store_lock:
            state = self.state_for(path)
            page = state["page"]
            if page["deleted"] or state["reads"] < 2:
                return self.reply(409, {})
            state["deletes"] += 1
            page.update(deleted=True, updated_at=1760000090)
            state["revisions"].insert(0, dict(REVISION, id="history-delete", operation="DELETE",
                prev_content=page["content"], new_content="", prev_tags=page["tags"], new_tags=page["tags"],
                created_at=1760000090))
        return self.reply(200, {"deleted": PAGE_ID})

    def do_POST(self):
        path = urlsplit(self.path).path
        if "/api/wiki/" not in path:
            return super().do_POST()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        if not path.endswith("/api/wiki/pages/" + PAGE_ID + "/restore"):
            return self.reply(404, {})
        request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if request != {"revision_id": REVISION_ID}:
            return self.reply(400, {})
        with self.server.store_lock:
            state = self.state_for(path)
            page = state["page"]
            if not page["deleted"] or state["deletes"] != 1 or state["restores"] != 0:
                return self.reply(409, {})
            state["restores"] += 1
            state["revisions"].insert(0, dict(REVISION, id="history-restore", operation="RESTORE",
                prev_content=page["content"], prev_tags=page["tags"], created_at=1760000120))
            page.update(deleted=False, content=REVISION["new_content"], tags=REVISION["new_tags"], updated_at=1760000120)
            return self.reply(200, page)

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18478)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), WikiManagementHandler)
    server.instances = {}
    server.local_kv = {}
    server.task_feedbacks = {}
    server.store_lock = threading.Lock()
    server.wiki_states = {}
    server.serve_forever()
