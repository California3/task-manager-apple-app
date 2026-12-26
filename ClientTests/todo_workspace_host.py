"""Loopback-only synthetic Todo links and read-only workspace-file fixture."""
import argparse
import threading
from urllib.parse import parse_qs, urlsplit
from chat_host import Handler, ThreadingHTTPServer

TODO = "todo-waiting"
LINK = {"sid": "paused", "source": "owner", "linked_at": 1760000000}
FILE = {"path": "shared/deliverables/report.md", "size": 18, "mtime": 1760000010}

class TodoWorkspaceHandler(Handler):
    def extras_state(self, key):
        return self.server.todo_extras.setdefault(key, {"links": [dict(LINK)], "unlinks": 0, "reads": 0})

    def do_GET(self):
        request = urlsplit(self.path)
        instance, _, resource = request.path.partition("/api/")
        if resource not in (f"todos/{TODO}/sessions", f"todos/{TODO}/files", f"todos/{TODO}/file", "todo-workspace-audit"):
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        with self.server.store_lock:
            state = self.extras_state(instance)
            if resource.endswith("/sessions"):
                state["reads"] += 1
                return self.reply(200, {"todo_id": TODO, "links": state["links"]})
            if resource.endswith("/files"):
                return self.reply(200, {"workspace": "/fixture/workspace", "files": [FILE]})
            if resource == "todo-workspace-audit":
                return self.reply(200, {"unlinks": state["unlinks"], "reads": state["reads"],
                                        "paused": not self.server.instances[instance]["paused"].running})
        if parse_qs(request.query) == {"path": [FILE["path"]]}:
            return self.reply(200, dict(FILE, text="Todo workspace report", truncated=False))
        return super().do_GET()

    def do_DELETE(self):
        request = urlsplit(self.path)
        instance, _, resource = request.path.partition("/api/")
        if resource != f"todos/{TODO}/links/paused":
            return super().do_DELETE()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        with self.server.store_lock:
            state = self.extras_state(instance)
            if state["reads"] < 2 or len(state["links"]) != 1:
                return self.reply(409, {})
            state["unlinks"] += 1
            state["links"] = []
            return self.reply(200, {"unlinked": True})

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18483)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), TodoWorkspaceHandler)
    server.instances = {}
    server.local_kv = {}
    server.task_feedbacks = {}
    server.todo_extras = {}
    server.store_lock = threading.Lock()
    server.serve_forever()
