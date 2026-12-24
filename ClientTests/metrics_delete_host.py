"""Loopback synthetic fixture for exact-sheet deletion; no live service access."""
import copy
import sys
import threading
from chat_host import Handler, ThreadingHTTPServer


class MetricsDeleteHandler(Handler):
    def state(self, instance):
        return self.server.metric_instances.setdefault(instance, {
            "reads": 0, "deletes": 0, "exists": True,
            "target": {"id": "delete-target", "name": "Fixture Delete Target",
                       "row_count": 1, "created_at": 1, "updated_at": 1,
                       "columns": [{"key": "label", "label": "Language"}]},
            "rows": [{"id": 101, "sheet_id": "delete-target", "data": {"label": "Target row"}}],
        })

    other = {"id": "keep-sheet", "name": "Fixture Keep Sheet", "row_count": 1,
             "columns": [{"key": "label", "label": "Language"}]}

    def do_GET(self):
        _, route, _, instance = self.route()
        if not route or route[0] != "metrics":
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        with self.server.store_lock:
            state = self.state(instance)
            if route == ["metrics", "sheets"]:
                sheets = ([state["target"]] if state["exists"] else []) + [self.other]
                return self.reply(200, {"sheets": copy.deepcopy(sheets)})
            if route == ["metrics", "sheets", "keep-sheet"]:
                return self.reply(200, {"sheet": self.other, "rows": [
                    {"id": 102, "sheet_id": "keep-sheet", "data": {"label": "Keep row"}}]})
            if route == ["metrics", "sheets", "delete-target"]:
                state["reads"] += 1
                print("metric-sheet read", instance, state["reads"], flush=True)
                if state["reads"] == 2 and instance.endswith("8312"):
                    state["target"]["row_count"] = 2
                    state["target"]["updated_at"] = 2
                    state["rows"].append({"id": 103, "sheet_id": "delete-target", "data": {"label": "New row"}})
                if state["reads"] == 2 and instance.endswith("8313"):
                    state["exists"] = False  # externally deleted before confirmation
                if not state["exists"]:
                    return self.reply(404, {"detail": "sheet not found"})
                return self.reply(200, {"sheet": copy.deepcopy(state["target"]), "rows": copy.deepcopy(state["rows"])})
        return self.reply(404, {})

    def do_DELETE(self):
        _, route, query, instance = self.route()
        if not route or route[0] != "metrics":
            return self.reply(404, {})
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        if route != ["metrics", "sheets", "delete-target"] or query or int(self.headers.get("Content-Length") or 0):
            return self.reply(422, {"detail": "incorrect mutation target"})
        with self.server.store_lock:
            state = self.state(instance)
            state["deletes"] += 1
            print("metric-sheet DELETE", instance, state["deletes"], "after", state["reads"], "reads", flush=True)
            if (not state["exists"] or state["deletes"] != 1 or state["reads"] < 2 or
                    (instance.endswith("8312") and state["reads"] < 3)):
                return self.reply(422, {"detail": "unverified, duplicate or stale deletion"})
            if instance.endswith("8315"):
                return self.reply(405, {"detail": "method not supported"})
            state["exists"] = False
            deleted = "wrong-receipt" if instance.endswith("8314") else "delete-target"
            return self.reply(200, {"deleted": deleted})


if __name__ == "__main__":
    port = int(sys.argv[sys.argv.index("--port") + 1]) if "--port" in sys.argv else 18453
    server = ThreadingHTTPServer(("127.0.0.1", port), MetricsDeleteHandler)
    server.instances = {}
    server.metric_instances = {}
    server.store_lock = threading.Lock()
    server.serve_forever()
