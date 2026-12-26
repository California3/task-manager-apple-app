"""Loopback-only synthetic Tasks archive/restore mixed-outcome fixture."""
import argparse
import threading
from urllib.parse import parse_qs, urlsplit

from chat_host import Handler, ThreadingHTTPServer

class BulkHandler(Handler):
    def records(self, instance):
        return self.server.bulk_records.setdefault(instance, {
            name: dict(id=name, name=title, type="fixture", status=status,
                updated_at=1797408000, archived=False)
            for name, title, status in [
                ("bulk-safe", "Finished safe", "success"),
                ("bulk-changed", "Finished changed", "success"),
                ("bulk-lost", "Finished lost receipt", "failed"),
                ("bulk-running", "Active worker", "running"),
            ]
        })

    def do_GET(self):
        _, path, _, instance = self.route()
        if path[:1] != ["tasks"]:
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        query = parse_qs(urlsplit(self.path).query)
        with self.server.store_lock:
            records = self.records(instance)
            if path == ["tasks"]:
                archived = query.get("archived") == ["only"]
                term = query.get("q", [""])[0].casefold()
                rows = [dict(row) for row in records.values()
                    if row["archived"] == archived and term in row["name"].casefold()]
                return self.reply(200, {"tasks": rows})
            if path == ["tasks", "fixture-bulk-status"]:
                counts = self.server.bulk_writes.get(instance, {})
                return self.reply(200, {"writes": counts, "records": list(records.values())})
            if len(path) == 2 and path[1] in records:
                row = records[path[1]]
                if path[1] == "bulk-changed":
                    row["updated_at"] = 1797408000.125
                return self.reply(200, dict(row))
            if len(path) == 3 and path[1] in records and path[2] == "logs":
                return self.reply(200, {"logs": []})
        return self.reply(404, {})

    def do_POST(self):
        _, path, _, instance = self.route()
        if path[:1] != ["tasks"]:
            return super().do_POST()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        query = parse_qs(urlsplit(self.path).query)
        if (len(path) != 3 or path[-1] != "archive"
                or query not in ({"archived": ["true"]}, {"archived": ["false"]})
                or int(self.headers.get("Content-Length", 0))):
            return self.reply(400, {})
        with self.server.store_lock:
            records = self.records(instance)
            row = records.get(path[1])
            if not row or row["id"] not in ("bulk-safe", "bulk-lost"):
                return self.reply(409, {"detail": "Unsafe fixture target"})
            target = query["archived"] == ["true"]
            counts = self.server.bulk_writes.setdefault(instance, {})
            counts[path[1]] = counts.get(path[1], 0) + 1
            if target == row["archived"]:
                return self.reply(409, {"detail": "Replay"})
            row["archived"] = target
            if path[1] == "bulk-lost" and target:
                return self.reply(503, {})  # changed server state, no confirmed receipt
            return self.reply(200, dict(row))

    def do_DELETE(self):
        _, path, _, _ = self.route()
        if path[:1] == ["tasks"]:
            return self.reply(405, {"detail": "No bulk deletion"})
        return super().do_DELETE()

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18480)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), BulkHandler)
    server.instances = {}; server.store_lock = threading.Lock()
    server.bulk_records = {}; server.bulk_writes = {}; server.local_kv = {}; server.task_feedbacks = {}
    server.serve_forever()
