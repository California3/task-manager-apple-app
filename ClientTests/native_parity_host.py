"""Isolated loopback fixtures for native parity workflows; no production data."""
import argparse
import copy
import json
import threading
import time
from urllib.parse import urlsplit

from chat_host import ThreadingHTTPServer, Handler
from gallery_host import GalleryHandler
from metrics_host import MetricsHandler

class NativeParityHandler(GalleryHandler):
    token = "Bearer simulator-only"

    def parts(self):
        path = urlsplit(self.path).path
        prefix, sep, plugin = path.partition("/plugins/")
        if sep:
            return prefix, "plugin", plugin
        prefix, sep, api = path.partition("/api/")
        return prefix, "api", api if sep else ""

    def payload(self):
        return json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")

    def data(self, instance):
        return self.server.parity.setdefault(instance, {
            "worker": {"id": 65, "parent_sid": "sample", "title": "Persistent fixture worker",
                       "status": "idle", "runner": "sdk", "type": "instant", "queued_count": 0, "queued": [],
                       "final_summary": "Previous fixture response"},
            "worker_next": 1,
            "note": {"id": "sample", "title": "Fixture Session Note", "content": "# Original\n\nInitial text",
                     "folder": "work", "rev": 1, "updated_at": time.time()},
            "note_events": [], "listeners": 0,
        })

    def probe(self, i=0):
        status = "normal" if i < 10 else ("warning" if i == 10 else "abnormal")
        pid = "fixture-probe" if i == 0 else "fixture-probe-" + str(i)
        run = dict(id="fixture-run", probe_id=pid, started_at=time.time()-60, duration_ms=12,
                   exit_code=0, status=status, trend="initial", metrics={"latency_ms":12},
                   summary="Synthetic probe passed", stdout="Synthetic fixture output", stderr="", manual=False)
        return dict(id=pid, name="Fixture probe "+str(i+1), description="Synthetic read-only check",
                    script={"type":"shell","content":"printf 'fixture only'"},
                    interval_seconds=60, timeout_seconds=15, enabled=False, running=False, updated_at=100,
                    conditions=[{"name":"Fixture","expression":"exit_code == 0","status":"normal"}],
                    metrics=[{"key":"latency_ms","label":"Latency","unit":"ms","display":"primary",
                              "lower_is_better":True,"precision":1}], latest_run=run)

    def notebook_events(self, instance):
        if self.headers.get("Accept") != "text/event-stream":
            return self.reply(406, {})
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.send_header("Connection","close")
        self.end_headers()
        with self.server.store_lock:
            d = self.data(instance)
            d["listeners"] += 1
            cursor = len(d["note_events"])
        try:
            self.wfile.write(b": ready\n\n")
            self.wfile.flush()
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                with self.server.store_lock:
                    events = copy.deepcopy(d["note_events"][cursor:])
                    cursor += len(events)
                if events:
                    for event in events:
                        self.wfile.write(("data: " + json.dumps(event) + "\n\n").encode())
                    self.wfile.flush()
                else:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                time.sleep(0.35)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            with self.server.store_lock:
                d["listeners"] -= 1

    def gateway(self, instance):
        d = self.data(instance)
        return d.setdefault("gateway", {
            "channels":[{"id":"fixture-channel","name":"Fixture channel","type":"openai","status":"active","group":"fixture","models":["Fixture model"],"key_count":1,"response_time":91,"priority":0,"weight":1,"auth_type":"api_key","base_url":"https://example.invalid/v1","anthropic_base_url":"","path_style":"","tag":"","remark":"","test_model":"","auto_ban":True,"allow_private":True,"input_price_usd_per_million":0,"output_price_usd_per_million":0,"model_mapping":{},"header_override":{"Authorization":"synthetic-must-not-display"}}],
            "tokens":[{"id":"fixture-token","name":"Fixture token","status":"active","group":"fixture","unlimited_quota":True,"remain_quota_microusd":0,"spent_microusd":1000,"expired_time":-1,"rpm_limit":0,"tpm_limit":0,"max_concurrency":0,"model_limits":[],"model_limits_enabled":False,"allow_ips":"","key_prefix":"fixture","key":"synthetic-must-not-display"}],
            "pricing":[{"model_name":"Fixture model","quota_type":"tokens","model_ratio":1,"model_price":0.5,"completion_ratio":2,"cache_ratio":0.5,"description":"","tags":""}],
            "next_id":0, "mutations":[],
        })

    def gateway_write(self, instance, route, method):
        if self.headers.get("X-Settings-Token") != "fixture-settings":
            return self.reply(401,{})
        if self.headers.get("Authorization"):
            return self.reply(403,{})
        path = route.removeprefix("new-api/api/admin/").split("/")
        payload = self.payload()
        with self.server.store_lock:
            state = self.gateway(instance)
            state["mutations"].append((method,route))
            if path == ["channels","models","probe"] and method == "POST":
                return self.reply(200,{"models":["Fixture discovered model"]})
            if path == ["channels","batch"] and method == "POST":
                ids, action = payload.get("ids",[]), payload.get("action")
                if action not in ("enable","disable","delete") or not ids: return self.reply(400,{})
                if action == "delete": state["channels"][:] = [c for c in state["channels"] if c["id"] not in ids]
                else:
                    for row in state["channels"]:
                        if row["id"] in ids: row["status"] = "active" if action == "enable" else "disabled"
                return self.reply(200,{"ok":True})
            if path[0] == "channels" and len(path)==4 and path[2:] == ["models","fetch"] and method == "POST":
                from urllib.parse import parse_qs
                row=next((r for r in state["channels"] if r["id"]==path[1]),None)
                if not row: return self.reply(404,{})
                models=["Fixture discovered model"]
                if parse_qs(urlsplit(self.path).query).get("apply")==["1"]: row["models"]=models
                return self.reply(200,{"models":models})
            if path[0]=="channels" and len(path)==3 and path[2]=="test" and method=="POST":
                if not any(r["id"]==path[1] for r in state["channels"]): return self.reply(404,{})
                return self.reply(200,{"ok":True,"status_code":200,"latency_ms":12})
            if path[0]=="tokens" and len(path)==3 and path[2]=="cli-config" and method=="POST":
                if not any(r["id"]==path[1] for r in state["tokens"]): return self.reply(404,{})
                rotate = bool(payload.get("rotate"))
                return self.reply(200,{"written":{t:True for t in payload.get("targets",[])}, "rotated":rotate, **({"key":"fixture-one-time-rotated"} if rotate else {})})
            if path[0] not in ("channels","tokens","pricing"): return self.reply(404,{})
            rows = state[path[0]]
            key = "model_name" if path[0]=="pricing" else "id"
            if method=="POST" and len(path)==1:
                state["next_id"]+=1
                generated = "created-"+str(state["next_id"])
                if path[0]=="pricing":
                    row=next((r for r in rows if r["model_name"]==payload.get("model_name")),None)
                    if row is None: rows.append(copy.deepcopy(payload))
                    else: row.update(payload)
                    return self.reply(200,{"ok":True})
                if path[0]=="channels":
                    row={"id":generated,"status":"active","response_time":0,"key_count":len(payload.get("api_keys",[]))}
                    row.update({k:v for k,v in payload.items() if k not in ("api_keys","oauth","auth_json")})
                    rows.append(row)
                    return self.reply(200,{"channel":{"id":generated}})
                row={"id":generated,"status":"active","spent_microusd":0,"max_concurrency":0,"key_prefix":"one-time"}
                row.update(payload)
                rows.append(row)
                one_time = "fixture-one-time-new-key"
                if payload.get("name") == "Fixture uncertain": return self.reply(200,{"token":{"id":"wrong-receipt","key":one_time}})
                return self.reply(200,{"token":{"id":generated,"key":one_time}})
            if len(path)==2:
                from urllib.parse import unquote
                target=unquote(path[1])
                row=next((r for r in rows if r[key]==target),None)
                if row is None: return self.reply(404,{})
                if method=="DELETE": rows.remove(row); return self.reply(200,{"ok":True})
                if method=="PATCH" and path[0]!="pricing":
                    if "api_keys" in payload: row["key_count"]=len(payload["api_keys"])
                    row.update({k:v for k,v in payload.items() if k not in ("api_keys","oauth","auth_json")})
                    return self.reply(200,{"ok":True})
            return self.reply(404,{})

    def do_GET(self):
        instance, kind, route = self.parts()
        if instance.endswith("000000132005"):
            if kind == "api" and route == "plugins":
                return self.reply(200, {"plugins": [{"id":"new-api","label":"New API","configured":True,"running":True,"has_http":True}]})
            if kind == "plugin" and route.startswith("new-api/api/admin/"):
                if self.headers.get("X-Settings-Token") != "fixture-settings":
                    return self.reply(401,{})
                if self.headers.get("Authorization"):
                    return self.reply(403,{})
                section = route.removeprefix("new-api/api/admin/")
                with self.server.store_lock:
                    state = self.gateway(instance)
                    if section in ("channels","tokens","pricing"):
                        return self.reply(200,{section:copy.deepcopy(state[section])})
                    if section == "overview":
                        overview = {"hours":24,"totals":{"requests":41,"ok_requests":40,"total_tokens":9000,"cost_microusd":250000,"avg_latency_ms":91.5,"usage_missing":1},"top_models":[{"model":"Fixture model","requests":41,"total_tokens":9000,"cost_microusd":250000}],"top_channels":[{"channel_id":"fixture-channel","requests":41,"total_tokens":9000,"cost_microusd":250000}],"channels":len(state["channels"]),"tokens":len(state["tokens"]),"pricing":len(state["pricing"])}
                        return self.reply(200,overview)
                    if section == "logs":
                        from urllib.parse import parse_qs
                        q = parse_qs(urlsplit(self.path).query)
                        model = q.get("model",[""])[0]
                        status = q.get("status",[""])[0]
                        logs = [{"id":"fixture-log","created_at":time.time(),"model":"Fixture log model","channel_id":"fixture-channel","status":"ok","http_status":200,"latency_ms":91,"total_tokens":123,"cost_microusd":100}]
                        return self.reply(200,{"logs":[l for l in logs if (not model or model==l["model"]) and (not status or status==l["status"])]})
                    return self.reply(404,{})
            if kind == "plugin" and route.startswith("new-api"):
                return self.reply(405,{})
        worker_fixture = instance.endswith("000000125001")
        notebook_fixture = instance.endswith("000000125002")
        sentinel_fixture = instance.endswith("000000125003") or instance.endswith("000000000263")
        if worker_fixture and kind == "api" and route == "claudes/sample/subagents":
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            with self.server.store_lock:
                worker = copy.deepcopy(self.data(instance)["worker"])
            return self.reply(200, {"subagents":[worker]})
        if (notebook_fixture or sentinel_fixture) and kind == "api" and route == "plugins":
            return self.reply(200, {"plugins": [
                {"id":"notebook","label":"Notebook","configured":True,"running":True,"has_http":True},
                {"id":"sentinel-probe","label":"Sentinel Probe","configured":True,"running":True,"has_http":True},
            ]})
        if sentinel_fixture and kind == "plugin" and route.startswith("sentinel-probe/api/probes"):
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            suffix = route.removeprefix("sentinel-probe/api/probes").strip("/")
            if not suffix:
                return self.reply(200, {"items":[self.probe(i) for i in range(12)], "version":"fixture", "max_concurrent":2})
            probe = self.probe()
            if suffix == "fixture-probe/runs":
                return self.reply(200, {"probe":probe, "items":[probe["latest_run"]]})
            if suffix == "fixture-probe/runs/fixture-run":
                return self.reply(200, probe["latest_run"])
            return self.reply(404,{})
        if notebook_fixture and kind == "plugin" and route.startswith("notebook/api/"):
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            route = route.removeprefix("notebook/api/")
            if route == "events":
                return self.notebook_events(instance)
            with self.server.store_lock:
                d = self.data(instance); note = copy.deepcopy(d["note"])
            if route == "folders":
                return self.reply(200, {"folders":[{"id":"work","name":"Work"}]})
            if route == "notes":
                return self.reply(200, {"notes":[note] if note else []})
            if route == "notes/sample":
                return self.reply(200, note) if note else self.reply(404,{})
        if notebook_fixture and route == "fixture-notebook-status":
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            with self.server.store_lock:
                d = self.data(instance)
                return self.reply(200, {"listeners": d["listeners"], "note": d["note"]})
        return super().do_GET()

    def do_POST(self):
        instance, kind, route = self.parts()
        if instance.endswith("000000132005") and kind == "api" and route == "settings/unlock":
            return self.reply(200,{"token":"fixture-settings"}) if self.payload() == {"password":"fixture-admin"} else self.reply(401,{})
        if instance.endswith("000000132005") and kind == "plugin" and route.startswith("new-api/api/admin/"):
            return self.gateway_write(instance,route,"POST")
        if instance.endswith("000000125001") and route.startswith("claudes/sample/subagents/65/"):
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            payload = self.payload()
            action = route.removeprefix("claudes/sample/subagents/65/")
            with self.server.store_lock:
                d = self.data(instance); w = d["worker"]
                if w["status"] == "released":
                    return self.reply(409,{})
                if action == "send":
                    text = payload.get("text")
                    if not isinstance(text,str) or not text:
                        return self.reply(400,{})
                    if w["status"] == "idle":
                        w.update(status="running", final_summary="First continued fixture response")
                    elif w["status"] == "running":
                        w["queued"].append({"n":d["worker_next"],"text":text})
                        d["worker_next"] += 1
                    else:
                        return self.reply(409,{})
                elif action == "interrupt" and payload == {"reason":"user"} and w["status"] == "running":
                    w.update(status="idle")
                elif action == "release" and payload == {"reason":"user"}:
                    w.update(status="released",queued=[])
                elif action.startswith("queue/") and action.endswith("/cancel") and not payload:
                    n = int(action.split("/")[1])
                    if n not in [q["n"] for q in w["queued"]]:
                        return self.reply(409,{})
                    w["queued"] = [q for q in w["queued"] if q["n"] != n]
                    w["queued_count"] = len(w["queued"])
                    return self.reply(200, {"snapshot":copy.deepcopy(w)})
                else:
                    return self.reply(400,{})
                w["queued_count"] = len(w["queued"])
                return self.reply(200,copy.deepcopy(w))
        if instance.endswith("000000125002"):
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            if kind == "plugin" and route == "notebook/api/notes/ensure-session":
                self.payload()
                with self.server.store_lock:
                    return self.reply(200,{"note":copy.deepcopy(self.data(instance)["note"])})
            if kind == "api" and route == "fixture-notebook-remote-update":
                payload = self.payload()
                with self.server.store_lock:
                    d = self.data(instance); note = d["note"]
                    note.update(content=payload["content"],rev=note["rev"]+1,updated_at=time.time())
                    d["note_events"].append({"type":"note","id":"sample","op":"update","rev":note["rev"]})
                    return self.reply(200,note)
        # Retain all ordinary synthetic chat behavior, never forward to a real service.
        return Handler.write_chat(self)

    def do_PATCH(self):
        instance, kind, route = self.parts()
        if instance.endswith("000000132005") and kind == "plugin" and route.startswith("new-api/api/admin/"):
            return self.gateway_write(instance,route,"PATCH")
        return super().do_PATCH()

    def do_DELETE(self):
        instance, kind, route = self.parts()
        if instance.endswith("000000132005") and kind == "plugin" and route.startswith("new-api/api/admin/"):
            return self.gateway_write(instance,route,"DELETE")
        return super().do_DELETE()

    def do_PUT(self):
        instance, kind, route = self.parts()
        if instance.endswith("000000125002") and kind == "plugin" and route == "notebook/api/notes/sample":
            if self.headers.get("Authorization") != self.token:
                return self.reply(403,{})
            payload = self.payload()
            with self.server.store_lock:
                d = self.data(instance); note = d["note"]
                if payload["rev"] < note["rev"]:
                    # A deterministic synthetic, disjoint append merge. This is only
                    # a wire/UI regression, not a replica of the server merge algorithm.
                    suffix = payload["content"].removeprefix(payload["base_content"])
                    if not payload["content"].startswith(payload["base_content"]):
                        return self.reply(409, {"detail":"Synthetic merge conflict"})
                    note["content"] += suffix
                    note["merged"] = True
                else:
                    note["content"] = payload["content"]
                    note["merged"] = False
                if "title" in payload:
                    note["title"] = payload["title"]
                note.update(rev=note["rev"]+1,updated_at=time.time())
                d["note_events"].append({"type":"note","id":"sample","op":"update","rev":note["rev"]})
                return self.reply(200,copy.deepcopy(note))
        return self.reply(405, {})

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18472)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1",args.port),NativeParityHandler)
    server.instances = {}; server.store_lock = threading.Lock(); server.parity = {}
    server.local_kv = {}; server.task_feedbacks = {}; server.plugin_running = True
    server.live_executor = False; server.executor_log_calls = 0; server.created_rules = []
    server.fixture_scheme = "http"; server.extrema = False; server.imported_sheets = []
    server.metric_rows = MetricsHandler.rows[:]; server.long_preview = False
    server.upload_ui = False; server.upload_ui_name = ""
    server.empty_accounts = True; server.new_accounts = {}
    server.skill_share_calls = 0
    server.serve_forever()
