"""Isolated read-only Home global search fixture; never contacts another host."""
import json
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit
from chat_host import Chat, Handler, ThreadingHTTPServer

TOKEN = "Bearer simulator-only"
FILE = {"id":"needle-file", "filename":"Needle file.bin", "size":42, "description":"Exact global-search file metadata", "uploaded_at":1797000000}
TODO = {"id":"needle-todo", "title":"Needle Todo", "status":"waiting_user", "updated_at":1797000000, "body":"Exact global-search Todo brief"}
TASK = {"id":"job-sample", "name":"Needle task", "type":"bg-runner", "status":"done", "updated_at":1797000000, "archived":True, "message":"Exact global-search task message"}
WIKI = {"id":"needle-wiki", "title":"Needle Wiki", "summary":"Needle knowledge", "content":"## Exact global-search Wiki page", "tags":["fixture"], "updated_at":1797000000}
NOTE = {"id":"needle-note", "title":"Needle Notebook", "folder":"work", "excerpt":"Needle note excerpt", "content":"Exact global-search Notebook content", "rev":1, "updated_at":1797000000}
ACCOUNTS = [{"id":f"needle-{key}", "name":f"{key.title()} fixture mailbox", "email":f"{key}@example.invalid", "protocol":"ews"} for key in ("primary", "archive")]
MAIL = {account["id"]: {"id":"shared:opaque", "changekey":account["id"]+"-ck", "subject":f"Needle {account['id'].split('-')[-1]} message", "from_name":"Needle Fixture", "from":"fixture@example.invalid", "datetime_received":1797000000-index, "is_read":False} for index, account in enumerate(ACCOUNTS)}


class HomeSearchHandler(Handler):
    def do_GET(self):
        url = urlsplit(self.path)
        if "/plugins/notebook/api/" in url.path:
            if self.headers.get("Authorization") != TOKEN: return self.reply(403,{})
            subpath = url.path.split("/plugins/notebook/api/",1)[1]
            params = parse_qs(url.query)
            if subpath == "notes":
                q = params.get("q",[""])[0].lower()
                return self.reply(200,{"notes":[NOTE] if not q or q in NOTE["title"].lower() else []})
            if subpath == "folders": return self.reply(200,{"folders":[{"id":"work","name":"Work"}]})
            if subpath == "notes/needle-note": return self.reply(200,NOTE)
            if subpath == "events": return self.reply(404,{})
            return self.reply(404,{})
        instance, _, route = url.path.partition("/api/")
        params = parse_qs(url.query)
        term = params.get("q",[""])[0].lower()
        if route in ("claudes/search","claudes/pins","wiki/search") and not term:
            print("FAIL empty search",route,flush=True); return self.reply(400,{})
        if route in ("claudes", "claudes/search", "claudes/pins", "wiki/pages", "wiki/search", "wiki/pages/needle-wiki", "tasks", "tasks/job-sample", "todos", "todos/needle-todo", "files", "files/needle-file", "mails/accounts", "mails/rules") or route.startswith("mails/accounts/"):
            if self.headers.get("Authorization") != TOKEN:
                print("FAIL auth",route,flush=True); return self.reply(403,{})
        if term:
            print("Search fixture", route, repr(term),flush=True)
        if route == "claudes":
            chats,_,_,_ = self.route()
            with self.server.store_lock:
                sample = chats["sample"]
                sample.title = "Needle chat"
                sample.turns = [dict(sample.turn("assistant", "Exact global-search message content"), uuid="needle-event")]
                sample.announce_ready = False
                rows = [sample.state(), dict(chats["working"].state(), title="Needle locked session", locked=True)]
            return self.reply(200,{"sessions":rows})
        if route == "claudes/search":
            if params.get("limit") != ["36"]: return self.reply(422,{})
            if term == "slow":
                time.sleep(4)
                return self.reply(200,{"results":[{"sid":"sample","event_uuid":"old-event","snippet":"STALE QUERY RESULT","role":"user"}],"session_results":[],"truncated":False})
            return self.reply(200,{"results":[{"sid":"sample","event_uuid":"needle-event","snippet":"Needle exact message","role":"assistant"},
                         {"sid":"working","event_uuid":"locked-event","snippet":"LOCKED PRIVATE SNIPPET","role":"user"},
                         {"sid":"not-in-roster","event_uuid":"missing-event","snippet":"MISSING PRIVATE SNIPPET","role":"user"}],
                         "session_results":[{"sid":"sample","source":"timeline","snippet":"Needle metadata"}],"truncated":False} if term=="needle" else {"results":[],"session_results":[]})
        if route == "claudes/pins":
            return self.reply(200,{"pins":[{"sid":"sample","uuid":"needle-event","preview":"Needle pinned message","role":"assistant"},{"sid":"working","uuid":"locked-event","preview":"LOCKED PIN SNIPPET"}],"has_more":False} if term=="needle" else {"pins":[]})
        if route == "wiki/search": return self.reply(200,{"rows":[{"page":WIKI}] if term=="needle" else []})
        if route == "wiki/pages": return self.reply(200,{"rows":[WIKI],"all_tags":[]})
        if route == "wiki/pages/needle-wiki": return self.reply(200,{"page":WIKI})
        if route == "tasks":
            if term and params.get("archived") != ["all"]: return self.reply(422,{})
            return self.reply(200,{"tasks":[TASK] if not term or term=="needle" else []})
        if route == "tasks/job-sample": return self.reply(200,TASK)
        if route == "todos": return self.reply(200,{"todos":[TODO] if not term or term=="needle" else []})
        if route == "todos/needle-todo": return self.reply(200,TODO)
        if route == "todos/needle-todo/questions": return self.reply(200,{"questions":[]})
        if route == "files": return self.reply(200,{"files":[FILE] if not term or term=="needle" else [],"facets":{"sources":[],"total_count":1,"total_size":42}})
        if route == "files/needle-file": return self.reply(200,FILE)
        if route == "mails/accounts": return self.reply(200,{"accounts":ACCOUNTS})
        if route == "mails/rules": return self.reply(200,{"rules":[]})
        if route.startswith("mails/accounts/") and route.endswith("/messages"):
            account = route.split("/")[2]
            if "force" in params or "body" in params:
                print("FAIL excessive mail search",route,flush=True); return self.reply(422,{})
            value = params.get("subject",params.get("from",[""]))[0].lower()
            return self.reply(200,{"messages":[MAIL[account]] if account in MAIL and (not value or value=="needle") else []})
        if route.startswith("mails/accounts/") and route.endswith("/rules"): return self.reply(200,{"rules":[]})
        return super().do_GET()

    def do_POST(self):
        path=urlsplit(self.path).path.partition("/api/")[2]
        if path.startswith("mails/accounts/") and path.endswith("/message"):
            if self.headers.get("Authorization") != TOKEN:return self.reply(403,{})
            account=path.split("/")[2]
            row=MAIL.get(account)
            payload=json.loads(self.rfile.read(int(self.headers.get("Content-Length",0))))
            if not row or payload != {"message_id":row["id"],"changekey":row["changekey"]}:
                print("FAIL wrong account scoped identity",flush=True); return self.reply(422,{})
            return self.reply(200,dict(row,body_text="Exact "+account+" mail body"))
        # No mutation is needed for search, including opening a session.
        return self.reply(405,{})
    do_PATCH=do_POST
    do_DELETE=do_POST
    do_PUT=do_POST

if __name__=="__main__":
    port=int(sys.argv[1]) if len(sys.argv)>1 else 18553
    server=ThreadingHTTPServer(("127.0.0.1",port),HomeSearchHandler)
    server.instances={};server.store_lock=threading.Lock();server.local_kv={}
    server.serve_forever()
