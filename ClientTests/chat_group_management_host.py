"""Synthetic, loopback-only group management fixture. Never contacts a server."""
import json
import threading
from chat_host import Chat, Handler, ThreadingHTTPServer


class GroupManagementHandler(Handler):
    def local_state(self, chats, instance):
        with self.server.store_lock:
            if instance not in self.server.managed_groups:
                chats.clear()
                chats.update({key: Chat(key) for key in ("sample", "working", "garden", "paused")})
                chats["sample"].group_id = chats["working"].group_id = "alpha"
                chats["garden"].group_id = "beta"
                self.server.managed_groups[instance] = {
                    key: {"id": key, "name": title, "sort_order": n, "created_at": 100 + n, "updated_at": 100 + n}
                    for n, (key, title) in enumerate((("alpha", "Design"), ("beta", "Research")))
                }
            return self.server.managed_groups[instance]

    def do_GET(self):
        chats, path, query, instance = self.route()
        groups = self.local_state(chats, instance)
        if path not in (["claudes"], ["claudes", "groups"]):
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        with self.server.store_lock:
            rows = list(groups.values())
            sessions = [chat.state() for chat in chats.values()]
        return self.reply(200, {"groups": rows, **({"sessions": sessions} if path == ["claudes"] else {})})

    def do_DELETE(self):
        chats, path, _, instance = self.route()
        groups = self.local_state(chats, instance)
        if len(path) != 3 or path[:2] != ["claudes", "groups"]:
            return self.reply(404, {})
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        with self.server.store_lock:
            if path[-1] not in groups:
                return self.reply(404, {})
            moved = [chat for chat in chats.values() if chat.group_id == path[-1]]
            for chat in moved:
                chat.group_id = None
            del groups[path[-1]]
        print(f"Deleted synthetic group {path[-1]}; preserved {len(moved)} sessions", flush=True)
        return self.reply(200, {"ok": True, "moved_to_unclassified": len(moved)})

    def do_POST(self):
        chats, path, _, instance = self.route()
        groups = self.local_state(chats, instance)
        if path != ["claudes", "group-move"]:
            return super().do_POST()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        try:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            ids, destination = body["sids"], body["group_id"]
            source = body.get("expected_group_id")
            assert isinstance(ids, list) and ids and len(set(ids)) == len(ids) <= 100
            assert destination is None or destination in groups
            assert (source in groups) != (body.get("unclassified_only") is True)
        except (KeyError, ValueError, AssertionError, TypeError):
            return self.reply(422, {})
        with self.server.store_lock:
            if any(sid not in chats or chats[sid].group_id != source for sid in ids):
                return self.reply(409, {})
            for sid in ids:
                chats[sid].group_id = destination
        print(f"Moved {len(ids)} synthetic sessions; source guard verified", flush=True)
        return self.reply(200, {"ok": True, "group_id": destination, "moved": len(ids)})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 18569), GroupManagementHandler)
    server.instances = {}
    server.local_kv = {}
    server.task_feedbacks = {}
    server.managed_groups = {}
    server.store_lock = threading.Lock()
    server.serve_forever()
