"""Isolated loopback fixture for the native Chat group rename flow."""
import json
import threading
from chat_host import Handler, ThreadingHTTPServer


class GroupRenameHandler(Handler):
    def names(self, instance):
        return self.server.rename_groups.setdefault(instance, {"alpha": "Design", "beta": "Research"})

    def do_GET(self):
        _, path, _, instance = self.route()
        if path != ["claudes", "groups"]:
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        with self.server.store_lock:
            result = [{"id": key, "name": value} for key, value in self.names(instance).items()]
        return self.reply(200, {"groups": result})

    def do_PATCH(self):
        _, path, _, instance = self.route()
        if path != ["claudes", "groups", "alpha"]:
            return self.reply(404, {})
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        try:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        except (KeyError, ValueError):
            return self.reply(400, {})
        if body != {"name": "Product Design"}:
            return self.reply(422, {})
        with self.server.store_lock:
            names = self.names(instance)
            if names["alpha"] != "Design":
                return self.reply(409, {})
            names["alpha"] = body["name"]
        print("Renamed fixture group: alpha", flush=True)
        return self.reply(200, {"id": "alpha", "name": body["name"], "sort_order": 5})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 18539), GroupRenameHandler)
    server.instances = {}
    server.local_kv = {}
    server.task_feedbacks = {}
    server.rename_groups = {}
    server.store_lock = threading.Lock()
    server.serve_forever()
