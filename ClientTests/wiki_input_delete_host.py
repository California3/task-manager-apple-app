"""Isolated loopback Wiki Inputs deletion fixture. No connection to a real server."""
import argparse
import threading
from urllib.parse import urlsplit, parse_qs
from wiki_host import WikiHandler, ThreadingHTTPServer

TARGET = "6afe1300-e86d-4c53-8a27-0fa6c86fc001"
BYSTANDER = "6afe1300-e86d-4c53-8a27-0fa6c86fc002"

class InputDeleteHandler(WikiHandler):
    @staticmethod
    def item(iid, status):
        row = {"id": iid, "title": "Delete fixture input" if iid == TARGET else "Keep this bystander",
               "kind": "paste", "status": status, "created_at": 1760000000}
        if status == "done":
            row.update(processed_at=1760000020, page_id="fixture-wiki",
                       page={"id": "fixture-wiki", "title": "Fixture Wiki", "deleted": False})
        return row

    def state_for(self, path):
        key = path.split("/api/", 1)[0]
        case = key[-6:]
        state = self.server.input_states.setdefault(key, {"case": case, "reads": 0, "deletes": 0,
            "present": True, "status": "processing" if case == "132704" else "done"})
        return state

    def do_GET(self):
        url = urlsplit(self.path)
        if "/api/wiki/inputs" not in url.path:
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        with self.server.store_lock:
            state = self.state_for(url.path)
            suffix = url.path.split("/api/wiki/", 1)[1]
            if suffix == "inputs":
                rows = [self.item(BYSTANDER, "done")]
                if state["present"]:
                    rows.insert(0, self.item(TARGET, state["status"]))
                counts = {}
                for row in rows:
                    counts[row["status"]] = counts.get(row["status"], 0) + 1
                selected = parse_qs(url.query).get("status", [])
                if selected:
                    rows = [r for r in rows if r["status"] == selected[0]]
                return self.reply(200, {"rows": rows, "counts": counts})
            if suffix == "inputs/" + BYSTANDER:
                return self.reply(200, self.item(BYSTANDER, "done"))
            if suffix != "inputs/" + TARGET or not state["present"]:
                return self.reply(404, {})
            state["reads"] += 1
            if state["reads"] >= 2 and state["case"] == "132702":
                state["status"] = "processing"
            return self.reply(200, self.item(TARGET, state["status"]))

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        with self.server.store_lock:
            state = self.state_for(path)
            if not path.endswith("/api/wiki/inputs/" + TARGET):
                return self.reply(400, {"error": "Never delete result pages or the bystander"})
            state["deletes"] += 1
            if state["deletes"] != 1 or state["reads"] < 2 or state["status"] != "done":
                return self.reply(409, {"error": "No repeated or active-input deletion"})
            if state["case"] == "132705":
                return self.reply(405, {})
            state["present"] = False
            return self.reply(200, {"deleted": BYSTANDER if state["case"] == "132703" else TARGET})

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18479)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), InputDeleteHandler)
    server.instances = {}
    server.local_kv = {}
    server.task_feedbacks = {}
    server.input_states = {}
    server.store_lock = threading.Lock()
    server.serve_forever()
