"""Loopback-only HTTPS peer with independent synthetic sessions for client checks.

Latency fixtures (session ids) for the 1.0.2 delivery acceptance:
- latency-echo: delayed canonical user echo, slow assistant deltas, then the
  formal message and sdk_turn_done (optimistic bubble + streaming preview).
- latency-fail-once: first message POST fails with 500, later ones succeed
  (failed bubble -> Retry).
- latency-fail-always: every message POST fails (failed bubble -> Edit).
- latency-drop: partial delta lands, then the SSE feed is cut mid-reply while
  history already carries the full turn (auto-reconnect + catch-up).
/bounce/* answers every GET with 302 so clients can prove redirects are not
followed and credentials never leave the typed origin.
"""
import argparse
import json
from email.parser import BytesParser
from email.policy import default
import ssl
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit


def workspace_fixtures():
    import struct
    import zlib

    def chunk(kind, value):
        return struct.pack(">I", len(value)) + kind + value + struct.pack(">I", zlib.crc32(kind + value))

    pixel = (b"\x89PNG\r\n\x1a\n"
             + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
             + chunk(b"IDAT", zlib.compress(b"\x00\x24\xa0\xff"))
             + chunk(b"IEND", b""))
    return {
        "./docs/review notes.md": b"# Fixture notes\nA workspace text file.\n",
        "./data/summary.csv": b'Category,Count\r\n"North, West",12\r\nSouth,7\r\n',
        "./data/checkpoints.tsv": "Step\tStatus\nPreparation\tReady\n".encode(),
        "./data/settings.json": '{"works":true,"label":"Fixture JSON"}'.encode(),
        "./images/tm-workspace-confirmed-pixel.png": pixel,
    }


class Chat:
    def __init__(self, sid):
        self.sid = sid
        self.runner = "codex" if sid == "paused-codex" else "sdk"
        self.running = not sid.startswith("paused")
        self.replying = sid == "working"
        self.condition = threading.Condition()
        self.group_id = "alpha" if sid == "sample" else None
        self.title = "Sample chat" if sid == "sample" else sid.title()
        self.model = "orbit"
        self.queue = []
        self.test_workers = {}
        self.fork_executor = "fixture-remote" if sid == "fork-recovery" else ""
        self.fork_rejected = False
        self.used = 250
        self.drop_streams = False
        self.failed_once = False
        self.script = {
            "latency-echo": "echo",
            "latency-drop": "drop",
            "latency-fail-once": "fail-once",
            "latency-fail-always": "fail-always",
        }.get(sid)
        self.turns = [self.turn("assistant", "Ready for a message")]
        if sid == "image-chat":
            # 24×24 RGB PNG, sufficient to exercise the actual decoder and display path.
            import base64
            self.turns = [dict(self.turn("assistant", [
                {"type": "image", "source": {"type": "base64", "media_type": "image/png",
                 "data": base64.b64encode(CHAT_PHOTO_FIXTURE).decode("ascii")}}
            ]), uuid="inline-reply-photo")]
        if sid == "sample":
            self.turns[0]["timestamp"] = "2026-12-16T08:14:00.000Z"
            self.turns[0]["message"]["model"] = "test/previous-model-20261101"
        if sid == "reading":
            self.turns = [dict(self.turn("assistant", f"Field note {n}: the next observation follows the marked trail."),
                               uuid=f"read-{n:02d}") for n in range(1, 41)]
        elif sid == "scroll-stress":
            self.turns = []
            for n in range(1, 101):
                if n % 4 == 0:
                    content = [{"type": "tool_use", "id": f"stress-read-{n}", "name": "Read",
                                "input": {"file_path": f"/fixture/{n}.md", "description": f"Sample tool {n}"}},
                               {"type": "text", "text": f"**Scroll sample {n}**\n\n- Stable bullets\n- Check the sorted output."}]
                elif n % 7 == 0:
                    content = f"Scroll sample {n}\n\n| Item | Count |\n| --- | ---: |\n| Synthetic | {n} |"
                else:
                    content = f"**Scroll sample {n}**\n\nA longer line to exercise text wrapping, including `inline code` and a second sentence."
                self.turns.append(dict(self.turn("assistant", content), uuid=f"stress-{n}"))
        elif sid == "garden":
            self.turns = [dict(self.turn("assistant", "Garden journal: seedlings opened today."), uuid="garden-intro")]
        if sid == "composer-review":
            self.turns = [
                self.turn("user", "Review the evaluation data and suggest how to handle partial rows."),
                self.turn("assistant", "### Evaluation review\nStart with complete rows for the baseline. Keep partial rows in a separate slice so missing fields don’t skew the results."),
                self.turn("user", "Good. Put the proposed columns and validation checks into a short report."),
                self.turn("assistant", "### Quality check\n\n| Segment | Count |\n| --- | ---: |\n| Valid | 17 |"),
                self.turn("user", "<task-notification><task-id>fixture-42</task-id><status>completed</status><summary>Build finished</summary><event>Tests passed</event></task-notification>")
            ]
        if sid == "artifact-reference":
            self.title = "Artifact reference review"
            metadata = {"protocol": 1, "sid": sid, "artifacts": [{
                "id": "report-art", "title": "Change report", "type": "html",
                "path": "private-wire-only/fixture.html", "revision": "test-revision", "source": "active-panel"
            }]}
            self.turns = [self.turn("assistant", f"Earlier note {n}") for n in range(1, 13)]
            self.turns.append(self.turn("user", "<tm-artifact-context>\n" + json.dumps(metadata)
                                        + "\n</tm-artifact-context>\nRead the report and keep this original message."))
        if sid == "tool-records":
            self.turns = [
                self.turn("assistant", [
                    {"type": "text", "text": "Before tools"},
                    {"type": "thinking", "thinking": "Public fixture reasoning summary."},
                    {"type": "redacted_thinking", "thinking": "Not a public block", "data": "opaque-fixture"},
                    {"type": "tool_use", "id": "fixture-bash", "name": "Bash",
                     "input": {"command": "printf synthetic-output", "description": "Run the fixture"}},
                    {"type": "tool_use", "id": "fixture-monitor", "name": "Monitor",
                     "input": {"description": "Watch the fixture"}},
                    {"type": "text", "text": "After tools"},
                ]),
                self.turn("user", [{"type": "tool_result", "tool_use_id": "fixture-monitor", "is_error": True,
                                   "content": [{"type": "text", "text": "Synthetic timeout"}]}]),
                self.turn("user", [{"type": "tool_result", "tool_use_id": "fixture-bash",
                                   "content": "synthetic-output"}]),
            ]
        if sid == "system-cards":
            self.turns = [
                self.turn("user", '<task-done task-id="fixture-1" name="Build &amp; Test" status="success">**Verified**</task-done>'),
                self.turn("user", '<bg-intervention task-id="fixture-2" verdict="slow">assessment: Read the report</bg-intervention>'),
                self.turn("user", '<bg-task-progress task-id="fixture-3" iterations="12" health="flagged">Reading checkpoints</bg-task-progress>'),
                self.turn("user", '<bg-review check="coverage">**Review coverage**'),
                self.turn("user", '<subagent-result><id>17</id><title>Proofread</title><status>failed</status><duration_ms>4200</duration_ms><summary>**Read notes**</summary></subagent-result>\n\nAfter the card'),
            ]
        self.archive = self.turn("assistant", "Archived checkpoint")
        self.archive["uuid"] = "archived-checkpoint"
        self.pins = {self.archive["uuid"]: {"uuid": self.archive["uuid"], "preview": "Archived checkpoint",
                                            "text": "Archived checkpoint"}}
        if sid in ("insights", "paused-insights", "paused-rejected"):
            self.timeline_start = int(time.time()) // 60 * 60 - 7200
            self.archive = dict(self.turn("user", "Timeline source prompt in older history"),
                                uuid="timeline-source-prompt", timestamp=str(self.timeline_start + 23))
            self.turns = [dict(self.turn("user", "Later prompt, not the timeline target"),
                               timestamp=str(self.timeline_start + 7200)),
                          dict(self.turn("assistant", "The current reply is done."),
                               timestamp=str(self.timeline_start + 7210))]
        self.pi_requests = {}
        if sid == "pi-question":
            self.runner = "pi"
            self.pi_requests["pi-format"] = {"type": "runner_ui_request", "id": "pi-format",
                "method": "select", "title": "Choose export format", "options": ["JSON", "CSV"]}
        self.permission_requests = {}
        if sid in ("permission-plan", "permission-tool", "permission-question"):
            cases = {
                "permission-plan": ("fixture-plan", "ExitPlanMode", {"plan": "Check the report before publishing."}),
                "permission-tool": ("fixture-permission", "Read", {"file_path": "fixture-notes.txt"}),
                "permission-question": ("fixture-question", "AskUserQuestion", {"questions": [
                    {"question": "Which output do you prefer?", "header": "Output", "multiSelect": False,
                     "options": [{"label": "Summary", "description": "Brief"}, {"label": "Details", "description": "Full"}]}
                ]})
            }
            key, name, value = cases[sid]
            self.permission_requests[key] = {"type": "sdk_permission_request", "tool_use_id": key, "tool": name, "input": value}
            self.turns = [self.turn("assistant", [{"type": "tool_use", "id": key, "name": name, "input": value}])]
            if sid == "permission-plan":
                historical = {"type": "tool_use", "id": "fake-old-plan", "name": "ExitPlanMode",
                              "input": {"plan": "Historical plan without an active request."}}
                self.turns.insert(0, self.turn("assistant", [historical]))

        self.stream_requests = 0
        self.announce_ready = True
        self.frames = []

    @staticmethod
    def turn(role, text):
        return {"uuid": str(uuid.uuid4()), "type": role, "message": {"content": text}}

    def state(self):
        return {"id": self.sid, "title": self.title, "group_id": self.group_id,
                "created_at": time.time(), "updated_at": time.time(),
                "model": self.model, "runner": self.runner, "running": self.running,
                "replying": self.replying, "locked": False,
                **({"subagent_executor_pref": self.fork_executor} if self.sid == "fork-recovery" and self.fork_rejected else {}),
                "sdk_effort": getattr(self, "effort", ""), "sdk_max_thinking": getattr(self, "max_thinking", ""),
                "schedule_armed": self.sid in ("sample", "working", "composer-review"),
                "schedule_wake_at": 2000000000, "schedule_wake_title": "Check sample notes"}

    def receive(self, text):
        if text == "/compact":
            self.used = 50
            self.frames.extend([{"type": "sdk_busy", "busy": True}, {"type": "sdk_busy", "busy": False}])
            self.condition.notify_all()
        elif text == "fixture history-only echo":
            # Reply arrives over SSE before the user is visible in history.
            # The user event is never emitted on SSE, even after it persists.
            user = self.turn("user", text)
            reply = self.turn("assistant", "First reply arrived before user echo")
            self.turns.append(reply)
            self.frames.extend([{"type": "jsonl", "events": [reply]},
                                {"type": "sdk_busy", "busy": False}, {"type": "sdk_turn_done"}])
            self.condition.notify_all()
            def persist_user():
                time.sleep(6)
                with self.condition:
                    self.turns.insert(self.turns.index(reply), user)
                    self.condition.notify_all()
            threading.Thread(target=persist_user, daemon=True).start()
        elif self.script == "echo":
            threading.Thread(target=self._scripted_echo, args=(text,), daemon=True).start()
        elif self.script == "drop":
            threading.Thread(target=self._scripted_drop, args=(text,), daemon=True).start()
        else:
            turns = [self.turn("user", text), self.turn("assistant", "Received " + text)]
            self.turns.extend(turns)
            self.frames.append({"type": "jsonl", "events": turns})
            self.condition.notify_all()

    def _emit(self, frame, delay):
        time.sleep(delay)
        with self.condition:
            self.frames.append(frame)
            self.condition.notify_all()

    def _scripted_echo(self, text):
        """Delayed canonical user echo, slow deltas, then the formal reply.

        The user echo intentionally lags the POST so the client's optimistic
        bubble must cover the gap; the deltas concatenate to exactly the final
        assistant text so preview settle can retire it cleanly. Offsets are
        absolute seconds from the POST.
        """
        user = self.turn("user", text)
        reply = "Received " + text
        assistant = self.turn("assistant", reply)
        third = max(1, len(reply) // 3)
        chunks = [reply[:third], reply[third:2 * third], reply[2 * third:]]
        # The handoff UI test needs the whole preview measurable before finalization.
        settle_at = 8.5 if text.startswith("preview ") else 5.8
        schedule = [
            (0.0, {"type": "sdk_busy", "busy": True, "phase": "working"}, None),
            (1.0, {"type": "jsonl", "events": [user]}, user),
            (1.6, {"type": "sdk_assistant_delta", "text": chunks[0], "index": 0}, None),
            (3.1, {"type": "sdk_assistant_delta", "text": chunks[1], "index": 0}, None),
            (4.6, {"type": "sdk_assistant_delta", "text": chunks[2], "index": 0}, None),
            (settle_at, {"type": "sdk_busy", "busy": False, "phase": ""}, None),
            (settle_at, {"type": "jsonl", "events": [assistant]}, assistant),
            (settle_at, {"type": "sdk_turn_done"}, None),
        ]
        start = time.monotonic()
        for at, frame, turn in schedule:
            time.sleep(max(0.0, start + at - time.monotonic()))
            with self.condition:
                if turn is not None:
                    self.turns.append(turn)
                self.frames.append(frame)
                self.condition.notify_all()

    def _scripted_drop(self, text):
        """Full turn in history, one partial delta, then the feed is cut.

        The cut persists for 5 s so a reconnecting client observably shows its
        reconnecting notice across at least the 2 s and 4 s backoff steps, and
        so the turn is only recoverable through the history catch-up path (no
        `sdk_turn_done` ever arrives).
        """
        user = self.turn("user", text)
        reply = "Received " + text
        assistant = self.turn("assistant", reply)
        with self.condition:
            self.turns.extend([user, assistant])
            self.frames.append({"type": "jsonl", "events": [user]})
            self.frames.append({"type": "sdk_assistant_delta", "text": reply[:8], "index": 0})
            self.drop_streams = True
            self.condition.notify_all()
        time.sleep(5.0)
        with self.condition:
            self.drop_streams = False
            self.condition.notify_all()


CHAT_PHOTO_FIXTURE = b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x18\x00\x00\x00\x18\x08\x02\x00\x00\x00o\x15\xaa\xaf\x00\x00\x00\x1fIDATx\x9cc\x10\xc9x@\x15\xc40j\xd0\xa8A\xa3\x06\x8d\x1a4j\xd0\xa8A\x03o\x10\x00,\xc2\x0f.\xf6\xe0[0\x00\x00\x00\x00IEND\xaeB`\x82'

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        if self.path.startswith("/qa-artifact/") or any(suffix in self.path for suffix in ("000000000113/", "000000000115/", "000000000116/")):
            print(fmt % args, flush=True)

    def reply(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def route(self):
        url = urlsplit(self.path)
        instance, _, path = url.path.partition("/api/")
        with self.server.store_lock:
            if instance not in self.server.instances:
                self.server.instances[instance] = {
                    sid: Chat(sid) for sid in (
                        "sample", "working", "paused", "paused-codex", "paused-insights", "paused-rejected", "reading", "scroll-stress", "garden", "composer-review",
                        "latency-echo", "latency-fail-once", "latency-fail-always", "latency-drop", "system-cards", "tool-records", "insights", "artifact-reference",
                        "permission-plan", "permission-tool", "permission-question", "pi-question",
                    )
                }
                if instance.endswith("-000000000264"):
                    chat = self.server.instances[instance]["sample"]
                    chat.turns.append(chat.turn("assistant", "[Open synthetic notebook](http://127.0.0.1:7729/plugins/notebook/#note=sample)"))
                if instance.endswith("-000000000114"):
                    card = self.server.instances[instance]["sample"]
                    card.turns = [card.turn("assistant", '<workflow id="fixture"><phase><result>Nested ready</result></phase><status>Done</status></workflow>\nTrailing prose')]
                if instance == "/qa-artifact":
                    self.server.instances[instance] = {"sample": Chat("sample")}
                if instance.endswith("-000000000193"):
                    self.server.instances[instance] = {"fork-recovery": Chat("fork-recovery")}
                if instance.endswith("-000000000194"):
                    self.server.instances[instance] = {"composer-review": Chat("composer-review")}
                if instance.endswith("-000000000051"):
                    self.server.instances[instance] = {"image-chat": Chat("image-chat")}
                if instance.endswith("-000000000053"):
                    self.server.instances[instance] = {sid: Chat(sid) for sid in ("permission-plan", "working")}
                if instance.endswith("-000000000054"):
                    self.server.instances[instance] = {"permission-question": Chat("permission-question")}
                if instance.endswith("-000000000055"):
                    self.server.instances[instance] = {"latency-drop": Chat("latency-drop")}
                if instance.endswith("-000000000057"):
                    self.server.instances[instance] = {"working": Chat("working")}
                if instance.endswith("-000000000056"):
                    self.server.instances[instance] = {"scroll-stress": Chat("scroll-stress")}
                if instance.startswith("/test-relaunch-") or instance.endswith((
                    "-000000000095", "-000000000096", "-000000000097", "-000000000098",
                )):
                    self.server.instances[instance] = {"sample": Chat("sample")}
                if instance.endswith("-000000000041"):
                    child = Chat("fixture-local-worker")
                    child.turns = [dict(child.turn("assistant", f"Worker note {i:02d}"), uuid=f"worker-note-{i:02d}")
                                   for i in range(1, 13)]
                    self.server.instances[instance][child.sid] = child
                    self.server.instances[instance]["sample"].test_workers[41] = {
                        "id": 41, "parent_sid": "sample", "worker_sid": child.sid,
                        "title": "Paginated worker", "status": "done", "runner": "sdk"}
                if instance.endswith("-000000000197"):
                    import base64
                    child = Chat("fixture-rich-worker")
                    child.turns = [
                        dict(child.turn("assistant", [
                            {"type": "tool_use", "id": "rich-tool", "name": "Bash", "input": {"command": "echo sample"}},
                            {"type": "text", "text": "## Worker results\n\n**Verified**"},
                            {"type": "image", "source": {"type": "base64", "media_type": "image/png",
                                "data": base64.b64encode(CHAT_PHOTO_FIXTURE).decode("ascii")}},
                        ]), uuid="worker-rich-mixed"),
                        dict(child.turn("assistant", "Long worker report.\n" * 140), uuid="worker-rich-long"),
                    ]
                    self.server.instances[instance][child.sid] = child
                    self.server.instances[instance]["sample"].test_workers[197] = {
                        "id": 197, "parent_sid": "sample", "worker_sid": child.sid,
                        "title": "Rich worker", "status": "done", "runner": "sdk"}
                if instance.endswith("-000000000040"):
                    self.server.instances[instance]["working"].announce_ready = False
                if instance.endswith("-000000000005"):
                    roster = {sid: Chat(sid) for sid in ("working", "worker", "sample", "garden", "paused")}
                    roster["worker"].model = "orbit"
                    self.server.instances[instance] = roster
                if instance.endswith("-000000000007"):
                    sample = self.server.instances[instance]["sample"]
                    sample.turns = [sample.turn("assistant", "[Local fixture](http://127.0.0.1:7729/web-demo?mode=one#marker)")]
                if instance.endswith("-000000000083"):
                    sample = self.server.instances[instance]["sample"]
                    sample.announce_ready = False
                    table = ("| Language | Runs | Pass rate | Outcome |\n"
                             "| :--- | ---: | ---: | :--- |\n"
                             "| German | 2,432 | 98.1% | [Release notes](https://example.invalid/release) |\n"
                             "| French | 38 | 96.4% | Follow-up required |\n"
                             "| English | 16,208 | 100% | Verified against the baseline |")
                    sample.turns = [dict(sample.turn("assistant", "## Evaluation summary\n\n" + table),
                                         uuid="formatted-results-table")]
                if instance.endswith("-000000000041"):
                    busy = self.server.instances[instance]["working"]
                    busy.announce_ready = False
                    headline = "This session is being continued from a previous conversation that ran out of context."
                    section = "\n### Summary of the synthetic run\n\n- " + ("结论 and synthetic details. " * 60)
                    busy.turns = [
                        dict(busy.turn("user", headline + (section * 180)), uuid="long-context-handoff"),
                        *[dict(busy.turn("assistant", [{"type": "tool_use", "id": f"synthetic-{i}",
                                                       "name": "Read", "input": {"file_path": f"/fixture/log-{i}"}}
                                                      ]), uuid=f"synthetic-tool-{i}") for i in range(24)],
                        dict(busy.turn("assistant", "Newest reply after the long context handoff."),
                             uuid="newest-handoff-row"),
                    ]
                if instance.endswith("-000000000008"):
                    sample = self.server.instances[instance]["sample"]
                    # No extra SSE row after loading. A second layout pass could hide a bad first frame.
                    sample.announce_ready = False
                    wide = "sample_column_" * 96
                    sample.turns = [
                        dict(sample.turn("assistant", f"```text\n{wide}\n```\n\n| A | B | C | D |\n|---|---|---|---|\n| {wide} | north | east | south |"),
                             uuid="width-first"),
                        dict(sample.turn("assistant", [{"type": "tool_use", "name": "Read", "id": "wide-read",
                                                        "input": {"file_path": "/fixture/" + wide}}]), uuid="width-tool"),
                        *[sample.turn("assistant", f"Observation {i}. A short entry from the garden journal.") for i in range(18)],
                        dict(sample.turn("assistant", "Garden observations. " + "The seedlings grew beside the window. " * 10
                                         + "End of the field notes."), uuid="width-tail"),
                    ]
            return self.server.instances[instance], [unquote(part) for part in path.split("/")], parse_qs(url.query), instance

    def executor_lock_route(self):
        # Only this explicit local fixture prefix uses a simulated gateway.
        request = urlsplit(self.path)
        instance, _, rest = request.path.partition("/api/")
        if not instance.startswith("/executor-lock-test-"):
            return False
        if self.headers.get("Authorization") != "Bearer gateway-fixture":
            self.reply(401, {"detail": "gateway token required"})
            return True
        if rest == "executors/lock" and self.command == "GET":
            self.reply(200, {"locked": True, "ttl": 86400})
            return True
        if rest == "executors/unlock" and self.command == "POST":
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if payload != {"password": "fixture-lock-password"}:
                self.reply(401, {"detail": "password did not match"})
                return True
            token = str(uuid.uuid4())
            with self.server.store_lock:
                self.server.__dict__.setdefault("executor_lock_tokens", {})[instance] = token
            self.reply(200, {"token": token, "ttl": 86400})
            return True
        route = rest.split("/", 3)
        if len(route) != 4 or route[0] not in ("proxy", "sse-proxy") or route[1] != "12345678-1234-4321-8765-123456789abc" or route[2] != "7729":
            self.reply(401, {"detail": "no direct fallback"})
            return True
        actual = self.headers.get("X-Tab-Token")
        with self.server.store_lock:
            expected = getattr(self.server, "executor_lock_tokens", {}).get(instance)
        if not expected or actual != expected or "tab_token" in parse_qs(request.query):
            self.reply(401, {"detail": "executor tab locked"})
            return True
        if route[0] == "sse-proxy":
            if self.command != "GET" or not route[3].endswith(("jsonl-stream", "logs/stream")) or self.headers.get("X-Proxy-Auth"):
                self.reply(400, {"detail": "dedicated SSE path and header-only auth required"})
                return True
        else:
            if route[3].endswith(("jsonl-stream", "logs/stream")) or self.headers.get("X-Proxy-Auth") != "Bearer simulator-only":
                self.reply(403, {"detail": "wrong proxy auth or streaming route"})
                return True
        self.path = instance + "/" + route[3] + ("?" + request.query if request.query else "")
        if route[3].startswith("plugins/artifacts/"):
            del self.headers["Authorization"]
        else:
            self.headers.replace_header("Authorization", "Bearer simulator-only")
        return False

    def home_mail_fixture(self):
        """Home test only: two EWS accounts deliberately share one opaque item ID."""
        request = urlsplit(self.path)
        instance, separator, suffix = request.path.partition("/api/mails/")
        if not separator or not instance.endswith("-000000000260"):
            return False
        if self.headers.get("Authorization") != "Bearer simulator-only":
            self.reply(403, {})
            return True
        accounts = [
            {"id": "home-primary", "name": "Primary fixture mailbox", "email": "primary@example.invalid", "protocol": "ews"},
            {"id": "home-archive", "name": "Archive fixture mailbox", "email": "archive@example.invalid", "protocol": "ews"},
        ]
        rows = {
            "home-primary": {"id": "shared:opaque", "changekey": "primary-ck", "subject": "Primary fixture digest",
                             "from_name": "Primary Fixture", "datetime_received": time.time() - 60, "is_read": False},
            "home-archive": {"id": "shared:opaque", "changekey": "archive-ck", "subject": "Archive fixture digest",
                             "from_name": "Archive Fixture", "datetime_received": time.time() - 120, "is_read": False},
        }
        if self.command == "GET" and suffix == "accounts":
            self.reply(200, {"accounts": accounts})
        elif self.command == "GET" and suffix == "rules":
            self.reply(200, {"rules": []})
        else:
            segments = suffix.split("/")
            account = segments[1] if len(segments) == 3 and segments[0] == "accounts" else None
            row = rows.get(account)
            if row and self.command == "GET" and segments[-1] == "messages":
                self.reply(200, {"messages": [row]})
            elif row and self.command == "POST" and segments[-1] == "message":
                payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                if payload != {"message_id": row["id"], "changekey": row["changekey"]}:
                    self.reply(422, {"error": "Incorrect account-scoped item identity"})
                else:
                    name = "Archive" if account == "home-archive" else "Primary"
                    self.reply(200, dict(row, body_text=name + " account exact body"))
            else:
                self.reply(404, {})
        return True

    def notebook_fixture(self):
        request = urlsplit(self.path)
        if request.path.startswith("/test-") and unquote(request.path).endswith("/plugins/notebook/assets/sample/fixture.png"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                self.reply(403, {})
            else:
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Content-Length", str(len(CHAT_PHOTO_FIXTURE)))
                self.end_headers()
                self.wfile.write(CHAT_PHOTO_FIXTURE)
            return True
        instance, separator, suffix = request.path.partition("/plugins/notebook/api/")
        if not separator or not instance.startswith("/test-"):
            return False
        if self.headers.get("Authorization") != "Bearer simulator-only":
            self.reply(403, {})
            return True
        if instance.endswith("-000000000261") and self.command == "GET" and suffix in ("folders", "notes", "notes/sample"):
            time.sleep(5)
        with self.server.store_lock:
            if not hasattr(self.server, "notebook_fixtures"):
                self.server.notebook_fixtures = {}
            store = self.server.notebook_fixtures.setdefault(instance, {
                "folders": [{"id": "work", "name": "Work notes"}],
                "notes": {"sample": {"id":"sample","title":"Fixture Session Note","content":"## First note\nSynthetic content.\n\n![Fixture image](assets/sample/fixture.png)","folder":"work","rev":1}}
            })
            notes = store["notes"]
            if instance.endswith("-000000000260") and "home-exact-note" not in notes:
                store["folders"].append({"id": "archive-notes", "name": "Archive notes"})
                notes["home-exact-note"] = {"id": "home-exact-note", "title": "Home exact notebook note",
                   "content": "Exact folder note body", "folder": "archive-notes", "rev": 1}
            if self.command == "GET" and suffix == "folders":
                self.reply(200, {"folders":store["folders"]})
            elif self.command == "GET" and suffix == "notes":
                self.reply(200, {"notes":[dict(n, excerpt="Synthetic note", updated_at=1760000000) for n in notes.values()]})
            elif suffix.startswith("notes/") and self.command == "GET":
                note = notes.get(suffix.split("/")[1])
                self.reply(200, note) if note else self.reply(404, {})
            elif self.command == "PUT" and suffix.startswith("notes/"):
                key = suffix.split("/")[1]
                payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                note = notes.get(key)
                if not note:
                    self.reply(404,{})
                elif payload.get("rev") != note["rev"] or payload.get("base_content") != note["content"]:
                    self.reply(409,{})
                else:
                    note.update(title=payload["title"], content=payload["content"], rev=note["rev"]+1)
                    self.reply(200, note)
            else:
                self.reply(404,{})
        return True

    def sentinel_fixture(self):
        request = urlsplit(self.path)
        instance, separator, suffix = request.path.partition("/plugins/sentinel-probe/api/probes")
        if not separator or not instance.startswith("/test-") or not instance.endswith(("-000000000260", "-000000000262", "-000000000263")):
            return False
        if self.headers.get("Authorization") != "Bearer simulator-only":
            self.reply(403, {})
            return True
        with self.server.store_lock:
            if not hasattr(self.server, "sentinel_fixtures"):
                self.server.sentinel_fixtures = {}
            now = time.time()
            probe_id = "fixture-probe"
            run = {"id": "fixture-run", "probe_id": probe_id, "started_at": now - 30,
                "duration_ms": 27.5, "exit_code": 0, "timed_out": False, "run_state": "completed",
                "status": "normal", "trend": "normal", "matched_condition": "Healthy",
                "metrics": {"latency_ms": 27.5, "reachable": True},
                "summary": "Synthetic probe passed", "stdout": "Synthetic fixture output",
                "stderr": "", "stdout_truncated": False, "stderr_truncated": False, "manual": False}
            store = self.server.sentinel_fixtures.setdefault(instance, {"probes": {
                probe_id: {"id": probe_id, "name": "Fixture health probe", "description": "Synthetic service health check",
                    "script": {"type": "shell", "content": "echo fixture"},
                    "interval_seconds": 60, "timeout_seconds": 15,
                    "conditions": [{"name": "Healthy", "expression": "exit_code == 0", "status": "normal"}],
                    "metrics": [{"key":"latency_ms", "label":"Latency", "unit":"ms", "display":"chart",
                                 "lower_is_better":True, "precision":1}],
                    "enabled": True, "next_run_at": now + 60, "updated_at": now - 100,
                     "running": False, "latest_run": run}}, "runs": {probe_id: [run] + [
                    dict(run, id="fixture-run-" + str(i), started_at=now-30-i*60,
                        duration_ms=value, metrics={"latency_ms":value, "reachable":True})
                    for i,value in enumerate([34.1, 23.6, 25.0, 37.0, 31.4, 22.3], 1)]}})
            probes, runs = store["probes"], store["runs"]
            path = suffix.strip("/").split("/") if suffix.strip("/") else []
            method = self.command
            body = {}
            if method in ("POST", "PUT"):
                size = int(self.headers.get("Content-Length", 0))
                body = json.loads(self.rfile.read(size)) if size else {}
            if method == "GET" and not path:
                self.reply(200, {"items":list(probes.values()), "version":"0.3.15", "max_concurrent":3})
            elif method == "POST" and not path:
                if not body.get("name") or not body.get("script"):
                    self.reply(400, {"detail":"Invalid fixture draft"})
                else:
                    new_id = "fixture-created"
                    saved = dict(body, id=new_id, next_run_at=None, updated_at=now, running=False, latest_run=None)
                    probes[new_id] = saved; runs[new_id] = []
                    self.reply(200, saved)
            elif not path or path[0] not in probes:
                self.reply(404, {})
            else:
                pid = path[0]
                probe = probes[pid]
                if method == "GET" and path[1:] == ["runs"]:
                    self.reply(200, {"items": runs.get(pid, []), "probe": probe})
                elif method == "GET" and len(path) == 3 and path[1] == "runs":
                    match = next((item for item in runs.get(pid, []) if item["id"] == path[2]), None)
                    self.reply(200, match) if match else self.reply(404, {})
                elif method == "PUT" and len(path) == 1:
                    probe.update(body, updated_at=now)
                    self.reply(200, probe)
                elif method == "POST" and path[1:] == ["toggle"]:
                    probe.update(enabled=not probe["enabled"], updated_at=now)
                    self.reply(200, probe)
                elif method == "POST" and path[1:] == ["run"]:
                    # Synthetic receipt only: never execute any script submitted by a UI test.
                    new_run = dict(run, id="fixture-manual-run", probe_id=pid, started_at=now, manual=True)
                    probe["latest_run"] = new_run
                    runs[pid] = [new_run] + runs.get(pid, [])
                    self.reply(200, {"ok":True, "probe_id":pid})
                elif method == "DELETE" and len(path) == 1:
                    del probes[pid]; runs.pop(pid, None)
                    self.reply(200, {"ok":True})
                else:
                    self.reply(404, {})
        return True

    def do_GET(self):
        if self.sentinel_fixture():
            return
        if self.home_mail_fixture():
            return
        if self.notebook_fixture():
            return
        if self.executor_lock_route():
            return
        request = urlsplit(self.path)
        if request.path.endswith("/web-demo") and request.path.startswith("/test-"):
            if self.headers.get("Authorization") or self.headers.get("X-Settings-Token") or self.headers.get("X-Tab-Token") or self.headers.get("X-Proxy-Auth"):
                return self.reply(403, {"error": "Native credentials must never reach a general web page"})
            if parse_qs(request.query) != {"mode": ["one"]}:
                return self.reply(400, {"error": "Query lost"})
            body = b"""<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>In-app browser fixture</title><h1>In-app browser fixture</h1><p id="marker">Server route preserved</p><p id="result">Waiting</p><script>document.getElementById('result').textContent=location.hash==='#marker'?'Fragment preserved':'Fragment missing';</script>"""
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if (request.path.startswith("/admin-auth-test-") or request.path.startswith("/test-00000000-0000-0000-0000-000000000101/")) and "/plugins/pi-runner/" in request.path and "/api/plugins/pi-runner/" not in request.path:
            if request.path.endswith("/plugins/pi-runner/"):
                content = b"""<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body{background:#81b6de;min-height:180vh;margin:0} h1,output,button{margin:12px}</style><button onclick="this.textContent='Check top control';document.querySelector('#top-result').textContent=document.querySelector('#top-result').textContent ? 'Top control works again' : 'Top control works'">Check top control</button><span id="top-result"></span><h1>Managed admin fixture</h1><output id="result">Waiting</output><output id="scope"></output>
<script>(async()=>{
try {
  const marker=localStorage.getItem('tm-settings-admin-tok');
  const headers={'X-Settings-Token':marker || 'missing'};
  const r=await fetch('api/config',{headers});
  document.querySelector('#result').textContent=r.ok && marker==='taskmanager-native-admin-session'?'Native admin authenticated':'Admin not available';
  const other=await fetch('api/status',{headers});
  document.querySelector('#scope').textContent=other.ok?'Non-admin endpoint stayed isolated':'Scope violation';
} catch(e) { document.querySelector('#result').textContent='Admin fixture failed'; }
})();</script>"""
                self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(content))); self.end_headers(); self.wfile.write(content)
                return
            if request.path.endswith("/plugins/pi-runner/api/config"):
                if self.headers.get("X-Settings-Token") != "fixture-admin-session":
                    return self.reply(401, {"detail": "admin token required"})
                return self.reply(200, {"ok": True})
            if request.path.endswith("/plugins/pi-runner/api/status"):
                return self.reply(403 if self.headers.get("X-Settings-Token") else 200, {})
            return self.reply(404, {})
        if request.path.startswith("/executor-lock-test-") and "/plugins/web-fixture/" in request.path:
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(403, {})
            body, mime = None, None
            if request.path.endswith("/plugins/web-fixture/"):
                body = b"""<!doctype html><html><head><meta name=viewport content='width=device-width'>
<link rel=stylesheet href='./style.css'></head><body>
<h1>Scoped plugin fixture</h1><button id=write>Verify interactive POST</button>
<output id=result>Waiting</output><a href='https://example.org/' target='_blank'>External link</a>
<script>
(async()=>{document.querySelector('#result').textContent=await (await fetch('./data')).text()})();
document.querySelector('#write').onclick=async()=>{
  let r=await fetch('./data',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({check:'native bridge'})});
  document.querySelector('#result').textContent=await r.text()
};
</script></body></html>"""
                mime = "text/html; charset=utf-8"
            elif request.path.endswith("/plugins/web-fixture/style.css"):
                body, mime = b"body{font:20px system-ui} output{display:block}", "text/css"
            elif request.path.endswith("/plugins/web-fixture/data"):
                body, mime = b"GET OK", "text/plain"
            if body is None: return self.reply(404, {})
            self.send_response(200)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if request.path.endswith("/qa-artifact/plugins/artifacts/static/proxy-test.js"):
            if self.headers.get("Authorization"):
                return self.reply(403, {})
            data = b"document.getElementById('proxy-script').hidden=false;"
            self.send_response(200)
            self.send_header("Content-Type", "application/javascript")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if request.path.endswith("/qa-artifact/plugins/artifacts/api/proxy-test"):
            if self.headers.get("Authorization"):
                return self.reply(403, {})
            return self.reply(200, {"marker": "Scoped API loaded"})
        if request.path.endswith("/plugins/artifacts/"):
            values = parse_qs(request.query)
            expected = {"sample-art": "Sample notes", "report-art": "Change report"}
            artifact_id = values.get("artifact", [""])[0]
            if (values.get("embed") != ["1"] or values.get("sid") not in (["sample"], ["composer-review"], ["artifact-reference"])
                    or artifact_id not in expected or self.headers.get("Authorization")):
                return self.reply(403, {})
            html = (
                '<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">'
                f'<h1>Preview: {expected[artifact_id]}</h1><button onclick="document.getElementById('
                "'preview'"
                ').hidden=false">Open preview</button><article id="preview" hidden>Artifact preview loaded</article>'
            ).encode()
            if request.path.startswith("/qa-artifact/"):
                html += ("""<article id="proxy-script" hidden>Scoped script loaded</article><article id="proxy-api"></article><article id="proxy-egress"></article>
<script>if (typeof RTCPeerConnection === 'undefined' && typeof WebSocket === 'undefined' && typeof WebTransport === 'undefined') document.getElementById('proxy-egress').textContent='Alternate transports disabled';</script>
<script src="static/proxy-test.js"></script>
<script>fetch('api/proxy-test').then(r=>r.json()).then(v=>document.getElementById('proxy-api').textContent=v.marker);</script>""").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return
        chats, path, query, instance = self.route()
        # A delayed primary transcript and a transient ctx 404. Reject an
        # implementation that launches decoration requests before core data.
        if instance.endswith("-000000000220"):
            priority = chats.get("sample")
            if priority is not None:
                if path == ["claudes", "sample", "messages"] and query == {"limit": ["50"]}:
                    if not getattr(priority, "priority_history", False):
                        time.sleep(3)
                        priority.priority_history = True
                if path == ["claudes", "sample"]:
                    priority.priority_state = True
                if path in (["claudes", "sample", "pins"], ["claudes", "sample", "timeline"],
                            ["claudes", "sample", "subagents"], ["claudes", "sample", "sdk", "context-usage"],
                            ["claudes", "sample", "sdk", "tasks"], ["plugins", "artifacts"]):
                    if not (getattr(priority, "priority_history", False) and getattr(priority, "priority_state", False)):
                        priority.priority_violation = True
                if path == ["claudes", "sample", "sdk", "context-usage"]:
                    if getattr(priority, "priority_violation", False):
                        return self.reply(409, {"detail": "Auxiliary request preceded first history and state"})
                    if not getattr(priority, "priority_ctx_failed", False):
                        priority.priority_ctx_failed = True
                        return self.reply(404, {"detail": "Context not yet available"})
        # The bounce surface is reachable through any typed prefix: the app
        # would build `/work/bounce/api/...` for `http://host:port/work`.
        if instance.rstrip("/").endswith("/bounce"):
            # Every GET answers 302: clients must surface the status instead of
            # following, so the Authorization header never leaves this origin.
            self.send_response(302)
            self.send_header("Location", "https://example.invalid/stolen")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        # Slash-completion fixtures share the same endpoint as the catalog.
        # Route their filtered searches to the composer fixtures below instead
        # of shadowing them with the unrelated Fixture tools response.
        term = query.get("q", [""])[0].lower()
        composer_search = path == ["skills"] and (
            instance == "/blue" or (bool(term) and any(term in name for name in ("review-notes", "outline")))
        )
        if not composer_search and (path in (["skills"], ["skills", "content"], ["kv"]) or path[:1] == ["kv"]):
            if path == ["skills"] and instance.endswith("-000000000088"):
                time.sleep(3)  # Give the center-of-pane UI regression a visible initial state.
            return self.local_catalog(path, query, instance)
        if instance == "/test-00000000-0000-0000-0000-000000000101":
            plugin = {"id":"pi-runner","label":"Pi Runner","running":True,"has_http":True,"configured":True}
            if path == ["plugins"]:
                return self.reply(200, {"plugins":[plugin]})
            if path == ["plugins", "pi-runner"]:
                return self.reply(200, plugin)
            if path == ["plugins", "pi-runner", "config"]:
                return self.reply(200, {"config_fields":[{"key":"DISPLAY_NAME","label":"Display Name"}],
                                        "values":{"DISPLAY_NAME":"Fixture name"}})
        if instance.startswith("/admin-auth-test-"):
            if path == ["settings", "lock"]:
                return self.reply(200, {"locked": True, "pid": 123, "boot_time": 100.0})
            if path == ["settings"]:
                if self.headers.get("X-Settings-Token") != "fixture-admin-session":
                    return self.reply(401, {})
                return self.reply(200, {"items": [{"name":"TM_PORT","group":"Server","type":"int","value":"7729","default":"7729","source":"file","set":True}]})
            if path == ["executors", "lock"]:
                return self.reply(200, {"locked": True})
            if path == ["executors"]:
                if self.headers.get("X-Tab-Token") != "fixture-executors-session" or self.headers.get("X-Settings-Token"):
                    return self.reply(401, {})
                return self.reply(200, {"executors": [{"id":"fixture-automatic-executor","name":"Automatic fixture executor","kind":"local","online":True}]})
            if path == ["plugins"]:
                return self.reply(200, {"plugins":[{"id":"pi-runner","label":"Pi Runner","running":True,"has_http":True,"configured":True}]})
            if self.headers.get("X-Settings-Token") or self.headers.get("X-Tab-Token"):
                return self.reply(403, {"detail": "unexpected privileged header"})
        if path == ["plugins"] and instance.endswith(("-000000000261", "-000000000262", "-000000000263")):
            return self.reply(200, {"plugins": [
                {"id": "notebook", "label": "Notebook", "running": True, "has_http": True, "configured": True},
                {"id": "sentinel-probe", "label": "Sentinel Probe", "running": True, "has_http": True, "configured": True}]})
        if path == ["plugins"] and instance.startswith("/executor-lock-test-"):
            return self.reply(200, {"plugins": [{"id": "web-fixture", "label": "Web fixture", "running": True, "has_http": True, "configured": True}]})
        if path == ["plugins", "artifacts"]:
            return self.reply(200, {"running": True, "has_http": True})
        if instance.endswith("/plugins/artifacts") and len(path) == 3 and path[0] == "sessions" and path[1] in ("working", "sample", "composer-review") and path[2] == "artifacts":
            artifacts = [{"id": "sample-art", "title": "Sample notes", "kind": "markdown"}]
            if path[1] == "sample":
                artifacts.append({"id": "report-art", "title": "Change report", "kind": "html"})
            return self.reply(200, {"artifacts": artifacts})
        if path == ["system", "status"]:
            if instance.endswith("-000000000260"):
                return self.reply(200, {"ts": time.time(), "cpu": {"percent": 23.0},
                    "memory": {"virtual": {"percent": 89.0, "total_gb": 64.0}},
                    "disk": {"percent": 95.0, "total_gb": 100.0}})
            return self.reply(200, {
                "ts": time.time(),
                "cpu": {"percent": 42.5, "cores_logical": 16, "load_1m": 0.62},
                "memory": {"virtual": {"percent": 73.5, "used_gb": 47.0, "total_gb": 64.0}},
                "disk": {"total_gb": 0.0, "used_gb": 0.0, "percent": 0.0},
                "gpus": [{"index": 0, "name": "Fixture GPU", "util_percent": 60.0,
                          "mem_used_mb": 8192, "mem_total_mb": 24576, "temperature_c": 62}],
                "sessions": {"total": 9, "pty": 2, "sdk": 7},
                "tm_process": {"rss_incl_children_gb": 0.72, "num_threads": 4, "open_fds": 27},
                "processes": [{"pid": 42, "name": "Fixture worker", "rss_mb": 32,
                               "cmdline_short": "should-not-be-displayed"}],
            })
        if path == ["claudes", "notify", "log"]:
            if query.get("hours") != ["12"]:
                return self.reply(400, {})
            ts = time.time()
            with self.server.store_lock:
                if not hasattr(self.server, "notice_baselines"):
                    self.server.notice_baselines = {}
                baseline = self.server.notice_baselines.setdefault(instance, ts)
            events = [
                {"id": 41, "ts": baseline - 600, "event": "completed", "heading": "Earlier fixture notice",
                 "body": "Older event", "bark": 0, "webhook": 0},
                {"id": 42, "ts": baseline - 30, "event": "attention", "heading": "Question is waiting",
                 "body": "Fixture notification details", "bark": 1, "webhook": 2},
            ]
            if instance.endswith("-000000000262"):
                events[1]["heading"] = "Notebook fixture notification"
                events[1]["link"] = "http://127.0.0.1:7729/plugins/notebook/#note=sample"
                events.append({"id": 44, "ts": baseline - 10, "event": "probe-abnormal",
                    "heading": "Sentinel fixture notification", "body": "Probe detail fixture",
                    "link": "http://localhost:7729/plugins/sentinel-probe/", "bark": 0, "webhook": 1})
            loopback = instance.endswith("-000000000117")
            linked = instance.endswith("-000000000116") or loopback
            if linked:
                events[1]["event"] = "claude-awaiting-user"
                events[1]["link"] = "https://previous-web-host.invalid/#tab=claudes&claude=sample"
                if loopback:
                    events[1]["event"] = "webhook"
                    events[1]["link"] = "127.0.0.1:7729/#tab=claudes&claude=sample"
            if linked or instance.endswith("-000000000115"):
                with self.server.store_lock:
                    if not hasattr(self.server, "notice_arrivals"):
                        self.server.notice_arrivals = {}
                    chat = self.server.instances[instance].get("sample")
                    if chat and chat.stream_requests > 0:
                        self.server.notice_arrivals.setdefault(instance, ts + 2)
                    arrival = self.server.notice_arrivals.get(instance)
                if arrival is not None and ts >= arrival:
                    events.append({"id": 43, "ts": arrival, "event": "attention",
                                   "heading": "New foreground notification", "body": "Banner fixture body",
                                   "bark": 0, "webhook": 0})
                    if linked:
                        events[-1]["event"] = "claude-session-exit"
                        events[-1]["link"] = "https://previous-web-host.invalid/#tab=claudes&claude=paused"
                        if loopback:
                            events[-1]["event"] = "webhook"
                            events[-1]["link"] = "http://127.0.0.1:7729/#tab=claudes&claude=paused"
            return self.reply(200, {"events": events})
        if path == ["health"]:
            return self.reply(200, {"ok": True, "known_statuses": []})
        if path == ["skills"]:
            names = ["blue-notes"] if instance == "/blue" else ["review-notes", "outline"]
            query_text = query.get("q", [""])[0].lower()
            return self.reply(200, {"skills": [{"name": name, "description": "Work with notes"} for name in names
                                                if query_text in name or query_text in "work with notes"]})
        if path[0] == "todos":
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            if path == ["todos", "settings"]:
                with self.server.store_lock:
                    value = getattr(self.server, "todo_limits", {}).get(instance, 2)
                return self.reply(200, {"max_concurrent": value, "default_budget_usd": 5})
            detail_only = {
                "todo-cancelled": "Archived Todo detail fetched",
                "todo-waiting": "Waiting Todo detail fetched",
            }
            rows = [
                {"id": "todo-cancelled", "title": "Archived Todo",
                 "status": "cancelled", "updated_at": 1797000000},
                {"id": "todo-waiting", "title": "Waiting Todo",
                 "status": "waiting_user", "updated_at": 1797000001},
            ]
            if len(path) == 3 and path[2] == "questions":
                with self.server.store_lock:
                    threads = self.server.__dict__.setdefault("todo_questions", {})
                    if instance.endswith("-000000000102") and path[1] == "todo-waiting":
                        threads.setdefault((instance, path[1]), [{"id": 1, "todo_id": path[1],
                            "question": "What is next?", "answer": "The fixture confirmed the next step.",
                            "status": "answered", "created_at": 1797000000, "answered_at": 1797000010}])
                    questions = list(threads.get((instance, path[1]), []))
                return self.reply(200, {"questions": questions})
            if path == ["todos", "todo-waiting", "file"]:
                if query != {"path": ["shared/discussion-tidy.md"]}:
                    return self.reply(400, {})
                with self.server.store_lock:
                    saved_summary = getattr(self.server, "todo_summaries", {}).get(instance)
                return self.reply(200, saved_summary) if saved_summary else self.reply(404, {})
            if path == ["todos", "todo-waiting", "fixture-tidy-count"]:
                with self.server.store_lock:
                    count = getattr(self.server, "todo_tidy_counts", {}).get(instance, 0)
                return self.reply(200, {"count": count})
            for row in rows:
                with self.server.store_lock:
                    saved = getattr(self.server, "todo_edits", {}).get((instance, row["id"]))
                if saved:
                    row.update(saved)
            if len(path) == 1:
                term = query.get("q", [""])[0].casefold()
                return self.reply(200, {"todos": [row for row in rows if term in row["title"].casefold()]})
            if len(path) == 2:
                selected = next((row for row in rows if row["id"] == path[1]), None)
                if selected:
                    return self.reply(200, dict({"body": detail_only[path[1]]}, **selected))
            return self.reply(404, {})
        if path[0] == "tasks":
            if len(path) == 3 and path[2] == "feedbacks":
                with self.server.store_lock:
                    feedback = list(getattr(self.server, "task_feedbacks", {}).get((instance, path[1]), []))
                if query.get("unacked") == ["true"]:
                    feedback = [row for row in feedback if row["acked_at"] is None]
                return self.reply(200, {"feedbacks": feedback})
            with self.server.store_lock:
                archive_states = self.server.__dict__.setdefault("task_archives", {})
                archives = {sid: archive_states.get((instance, "job-" + sid), False)
                            for sid in ("sample", "working")}
            rows = [{"id": "job-" + sid, "type": "bg-runner", "metadata": {"parent_sid": sid},
                     "name": "Index sample notes" if sid == "sample" else "Other work", "status": "running",
                     "updated_at": 100, "progress": 40, "archived": archives[sid]} for sid in ("sample", "working")]
            if instance.endswith("-000000000260"):
                # A representative multi-item alert card for wide Home QA.
                rows.extend({"id": "qa-failed-" + str(n), "type": "bg-runner",
                    "name": title, "status": "failed", "updated_at": time.time() - n * 16,
                    "archived": False} for n, title in enumerate([
                        "Synthetic model evaluation", "Fixture batch synchronization",
                        "Synthetic data indexing"], 1))
            if path == ["tasks"] and query == {"type": ["bg-runner"], "archived": ["hide"], "limit": ["500"]}:
                return self.reply(200, {"tasks": [row for row in rows if not row["archived"]]})
            if path == ["tasks"] and set(query) <= {"q", "archived"}:
                scope = query.get("archived", ["hide"])
                if scope not in (["hide"], ["only"]):
                    return self.reply(400, {})
                term = query.get("q", [""])[0].casefold()
                return self.reply(200, {"tasks": [row for row in rows
                    if term in row["name"].casefold() and row["archived"] == (scope == ["only"])]})
            if len(path) == 2:
                return self.reply(200, next((row for row in rows if row["id"] == path[1]), {}))
            if path == ["tasks", "job-sample", "logs"] and query == {"tail": ["100"]}:
                return self.reply(200, {"logs": [{"id": 1, "level": "info", "content": "Indexed two notes", "ts": 101}]})
            if path == ["tasks", "job-working", "logs"] and query == {"tail": ["100"]}:
                return self.reply(200, {"logs": [
                    {"id": 6, "ts": 1797000050, "level": "info", "content": "Fixture middle log"},
                    {"id": 2, "ts": 1797000100, "level": "info", "content": "Fixture newest log"},
                    {"id": 9, "ts": 1797000000, "level": "info", "content": "Fixture oldest log"},
                ]})
            return self.reply(404, {})
        if path == ["claudes"]:
            sessions = [chat.state() for chat in chats.values()]
            if instance.endswith("00000000-0000-4000-8000-000000000095"):
                sample = next(row for row in sessions if row["id"] == "sample")
                sample.update(running_tasks=1, running_bg_tasks=1, bg_watch_tasks=[
                    {"id": "tracked", "name": "Track external notes", "status": "remote_queued"},
                    {"id": "delivering", "name": "Await completion notification", "status": "success"},
                    {"id": "stale", "name": "Stale tracker", "status": "running", "stale": True},
                    {"id": "idle", "name": "Inactive tracker", "status": "unknown"},
                ])
            if instance.endswith("-000000000005"):
                for row in sessions:
                    if row["id"] == "worker":
                        row["running_bg_tasks"] = 1
                    if row["id"] == "working":
                        row["schedule_armed"] = False
            return self.reply(200, {"sessions": sessions})
        if path == ["claudes", "groups"]:
            return self.reply(200, {"groups": [{"id": "alpha", "name": "Design"}, {"id": "beta", "name": "Research"}]})
        if path == ["claudes", "runners"]:
            return self.reply(200, {"runners": [{"id": "sdk", "label": "Claude SDK", "transport": "headless-ndjson"}]})
        if path == ["settings", "env-profiles", "names"]:
            return self.reply(200, {"names": ["Lab fixture"]})
        if path == ["claudes", "search"]:
            term = query.get("q", [""])[0].casefold()
            results = []
            if term == "archived":
                results = [
                    {"sid": "paused", "event_uuid": "archived-checkpoint", "role": "assistant", "snippet": "Archived checkpoint"},
                    {"sid": "not-in-roster", "event_uuid": "private-hit", "role": "user", "snippet": "Unavailable conversation content"},
                ]
            return self.reply(200, {"results": results})
        if path == ["claudes", "browse-dirs"]:
            return self.reply(200, {"path": "/test", "parent": "/", "entries": [{"name": "project", "path": "/test/project"}]})

        if path in (["claudes", "runners", "sdk"], ["claudes", "runners", "codex"]):
            return self.reply(200, {"id": path[-1], "transport": "headless-ndjson",
                "metadata": {"skill_command_prefix": "$" if instance == "/blue" else "/"}, "features":
                {key: {"status": "native"} for key in (("compact", "model_set", "context_usage", "tasks", "server_info", "interrupt", "composer_modes", "effort_set", "thinking_set") if path[-1] == "sdk" else ("model_set", "effort_set"))}})
        if instance.endswith("00000000-0000-4000-8000-000000000003") and len(path) >= 2 and path[0] == "claudes":
            if path[1] == "runner-models":
                time.sleep(8)
            elif path[1:] == ["sample", "cost-tokens"]:
                time.sleep(8)
        catalog_session = chats.get(query.get("sid", [""])[0])
        if path == ["claudes", "runner-models", "sdk"] or (catalog_session and path == ["claudes", "runner-models", catalog_session.runner]):
            providers = [{"id": "test", "name": "Test", "models": [{"model": "orbit", "label": "Orbit"},
                                                                    {"model": "harbor", "label": "Harbor"}]}]
            if instance.endswith("00000000-0000-4000-8000-000000000196"):
                providers.extend({"id": f"provider-{n}", "name": f"Provider {n}", "models": [
                    {"model": f"fixture-{n}-{m:02}", "label": f"Catalog {n} Model {m:02}"}
                    for m in range(1, 16)]} for n in range(1, 4))
            return self.reply(200, {"configured_default": "orbit", "default_source": "Fixture runner settings",
                "default_group": "test", "supports_1m": path[-1] == "sdk", "providers": providers})
        if len(path) < 2 or path[0] != "claudes" or path[1] not in chats:
            return self.reply(404, {})
        chat = chats[path[1]]
        action = "/".join(path[2:])
        if instance.endswith("00000000-0000-4000-8000-000000000094") and action in ("memory", "timeline", "reports"):
            # Let the contents arrive while the user is paging.
            time.sleep(2.5)
        if action == "file":
            token = "simulator-blue" if instance == "/blue" else "simulator-only"
            if self.headers.get("Authorization") != "Bearer " + token:
                return self.reply(403, {})
            file_path = query.get("path", [""])[0]
            payload = CHAT_PHOTO_FIXTURE if chat.sid == "image-chat" and file_path == "./uploads/test-photo.png" else workspace_fixtures().get(file_path)
            if payload is None:
                return self.reply(404, {})
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        if chat.sid == "fixture-local-worker" and action == "messages":
            if query.get("before") == ["worker-cursor"]:
                question = {"type": "tool_use", "id": "worker-q", "name": "AskUserQuestion", "input": {
                    "questions": [{"header": "Release", "question": "Which checks ran?", "multiSelect": True,
                        "options": [{"label": "Unit tests"}, {"label": "Smoke tests"}]}]}}
                plan = {"type": "tool_use", "id": "worker-plan", "name": "ExitPlanMode",
                        "input": {"plan": "Review the release notes."}}
                result = {"type": "tool_result", "tool_use_id": "worker-q", "content": "Recorded: Unit tests, Smoke tests"}
                rows = [dict(chat.turn("assistant", [question, plan]), uuid="worker-archived-tools"),
                        dict(chat.turn("user", [result]), uuid="worker-archived-result"),
                        dict(chat.turn("assistant", "Archived worker note"), uuid="worker-archived")]
                return self.reply(200, {"messages": rows, "has_more": False})
            return self.reply(200, {"messages": chat.turns, "has_more": True, "oldest_ts": "worker-cursor"})
        if action == "stream-requests":
            with chat.condition:
                return self.reply(200, {"count": chat.stream_requests, "running": chat.running})
        if action == "jsonl-stream":
            with chat.condition:
                chat.stream_requests += 1
                if chat.sid == "paused-rejected":
                    return self.reply(503, {})
                if chat.sid == "paused-insights":
                    chat.running = True
                created_fixture = instance.endswith("000000000113") and chat.sid == "created"
                delayed_create = created_fixture and chat.stream_requests == 1
                if created_fixture:
                    chat.running = True
            if delayed_create:
                # Runner is ready, but SSE response headers are delayed.
                # Independent lifecycle reads and message POST must work.
                time.sleep(16)
            return self.stream(chat)
        if not chat.announce_ready and action == "messages" and query == {"limit": ["50"]}:
            time.sleep(3)  # Leave time to inspect the empty viewport. List previews stay fast.
        if instance.endswith("00000000-0000-4000-8000-000000000001") and path == ["claudes", "sample", "messages"] and query == {"limit": ["50"]}:
            time.sleep(10)  # Keep the first history request observable; sidebar previews stay fast.
        if instance.endswith("00000000-0000-4000-8000-000000000002") and path == ["claudes", "sample", "messages"] and query.get("before") == ["archive"]:
            time.sleep(10)  # Exercise the cancellable status before returning the pinned page.
        if instance.endswith("00000000-0000-4000-8000-000000000040") and path == ["claudes", "working", "messages"]:
            before = query.get("before", [""])[0]
            page = int(before.removeprefix("hidden-tail-")) if before.startswith("hidden-tail-") else 0
            if page == 30:
                row = dict(chat.turn("assistant", "Recovered after bounded history scan"), uuid="readable-beyond-the-cap")
                return self.reply(200, {"messages": [row], "has_more": False})
            return self.reply(200, {"messages": [chat.turn("tool", "Synthetic non-displayable event")],
                                    "has_more": True, "oldest_ts": f"hidden-tail-{page + 1}"})
        if instance.endswith("00000000-0000-4000-8000-000000000004") and path == ["claudes", "working", "messages"]:
            before = query.get("before", [""])[0]
            page = int(before.removeprefix("tools-only-")) if before.startswith("tools-only-") else 0
            if page == 1:
                time.sleep(2.5)
            if page == 20:
                row = dict(chat.turn("assistant", "Latest readable message before tool calls"), uuid="visible-before-tools")
                return self.reply(200, {"messages": [row], "has_more": False})
            return self.reply(200, {"messages": [chat.turn("tool", "Synthetic tool result")],
                                    "has_more": True, "oldest_ts": f"tools-only-{page + 1}"})
        with chat.condition:
            if action == "":
                value = chat.state()
            elif action == "queue":
                value = {"count": len(chat.queue), "queue": chat.queue}
            elif action == "memory":
                value = {"exists": True, "shared": True, "files": [
                    {"filename": "MEMORY.md", "title": "Index", "referenced": True},
                    {"filename": "review.md", "index_label": "Review conventions", "index_desc": "**Verified**",
                     "referenced": True, "wiki_source": {"id": "fixture-wiki", "stale": True}},
                    {"filename": "unindexed.md", "title": "Loose notes", "referenced": False},
                ]}
                if instance.endswith("00000000-0000-4000-8000-000000000084"):
                    value["files"].append({"filename": "large-format.md", "title": "Large Markdown note", "referenced": True})
            elif action == "memory/review.md":
                value = {"exists": True, "content": "## Review conventions\n\nKeep **fixture evidence** separate."}
            elif action == "memory/large-format.md":
                document = ("# Formatted long note\n\n| Evidence | State |\n| --- | --- |\n"
                            "| Markdown table cell | Verified |\n\n")
                document += "".join(f"## Field note {i}\n\n" +
                                    ("This longer paragraph keeps **emphasis** visible in later sections. " * 4) +
                                    "\n\n" for i in range(1, 71))
                value = {"exists": True, "content": document}
            elif action == "timeline":
                import datetime
                if hasattr(chat, "timeline_start"):
                    when = datetime.datetime.fromtimestamp(chat.timeline_start).strftime("%Y-%m-%d %H:%M")
                    value = {"exists": True, "markdown": f"# Timeline\n\n## {when} — Initial decision\n- Checked **two cases**"}
                else:
                    value = {"exists": False, "markdown": ""}
            elif action == "reports":
                value = {"dates": [{"date": "2026-12-15", "exists": True, "entry_count": 2},
                                   {"date": "2026-12-14", "exists": False, "entry_count": 1}]}
            elif action == "reports/2026-12-15":
                value = {"exists": True, "is_today": True, "entry_count": 2, "markdown": "## Daily review\n\n**Two records checked.**"}
            elif action == "reports/2026-12-14":
                value = {"exists": False, "is_today": False, "entry_count": 1, "markdown": ""}
            elif action == "messages":
                if chat.sid in ("insights", "paused-insights", "paused-rejected"):
                    before = str(chat.timeline_start + 7200)
                    if query.get("before") == [before]:
                        return self.reply(200, {"messages": [chat.archive], "has_more": False})
                    return self.reply(200, {"messages": chat.turns, "has_more": True, "oldest_ts": before})
                if query.get("before") == ["archive"]:
                    value = {"messages": [chat.archive], "has_more": False}
                else:
                    value = {"messages": chat.turns, "has_more": True, "oldest_ts": "archive"}
            elif action == "files":
                q = query.get("q", [""])[0].lower()
                files = [{"path": name, "name": name.rsplit("/", 1)[1], "size": len(contents)}
                         for name, contents in workspace_fixtures().items()]
                value = {"files": [f for f in files if q in f["path"].lower()], "truncated": False}
            elif action == "cost-tokens":
                value = {"total_tokens": 100, "input_tokens": 60, "output_tokens": 20,
                         "cache_read_input_tokens": 18, "cache_creation_input_tokens": 2,
                         "cache_hit_pct": 22.5, "cost_usd": 0.12, "by_model": {"orbit": {"cost_usd": 0.12}}}
            elif action == "sdk/context-usage":
                if instance.endswith("-000000000219") and chat.sid == "sample":
                    # Optional context failure concurrently removes the Design row.
                    chat.group_id = None
                    return self.reply(503, {"detail": "Context temporarily unavailable"})
                value = {"ok": True, "data": {"totalTokens": chat.used, "maxTokens": 1000}}
            elif action == "sdk/server-info":
                value = {"ok": True, "data": {"commands": [{"name": "inspect", "aliases": ["peek"],
                         "description": "Inspect a sample", "input": {"hint": "topic"}}, {"name": "clear"}]}}
            elif action == "pins":
                value = {"pins": list(chat.pins.values())}
            elif action == "subagents" and query == {"include_done": ["true"], "limit": ["80"]}:
                title = "Blue worker" if instance == "/blue" else "Review draft"
                result = "## Review result\n\n**Links verified**" if chat.sid == "composer-review" else "Two notes reviewed"
                value = {"subagents": [{"id": 7, "parent_sid": chat.sid, "title": title, "status": "completed",
                                        "runner": "sdk", "final_summary": result},
                                       {"id": 8, "parent_sid": "unrelated", "title": "Foreign worker", "status": "running"}]}
                if chat.sid == "sample" and instance.endswith("00000000-0000-4000-8000-000000000095"):
                    value["subagents"].append({"id": 9, "parent_sid": chat.sid, "title": "Running sample worker",
                                               "status": "running"})
                value["subagents"].extend(chat.test_workers.values())
            elif action == "sdk/tasks":
                value = {"ok": True, "tasks": [{"task_id": "note-check", "description": "Check note links",
                                                 "task_type": "monitor", "status": "running", "output_file": "sample.out",
                                                 "usage": {"tool_uses": 3}}] if chat.sid == "sample" else []}
                if chat.sid == "sample" and instance.endswith("00000000-0000-4000-8000-000000000095"):
                    value["tasks"].insert(0, {"task_id": "finished-check", "description": "Finished link check",
                                              "task_type": "monitor", "status": "completed"})
            elif action == "sdk/tasks/note-check/output" and chat.sid == "sample":
                value = {"ok": True, "task_id": "note-check", "content": "Both links resolved.", "truncated": True}
            elif action == "sdk/tasks/mismatch/output":
                value = {"ok": True, "task_id": "different", "content": "Wrong task", "truncated": False}
            else:
                return self.reply(404, {})
            self.reply(200, value)

    def local_catalog(self, path, query, instance):
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(403, {})
        skill = {"id": "skills/fixture-tools/SKILL.md", "name": "Fixture tools", "description": "Synthetic documentation",
                 "source": "user", "skill_dir_name": "fixture-tools", "model_disabled": False, "size": 110,
                 "modified_at": 1797400000, "companion_files": {"scripts": 2}}
        if path == ["skills"]:
            term = query.get("q", [""])[0].lower()
            entries = [skill] if not term or term in skill["name"].lower() else []
            return self.reply(200, {"skills": entries, "facets": {"marketplaces": [], "total": 1, "matching": len(entries)}})
        if path == ["skills", "content"]:
            if query.get("id") != [skill["id"]]:
                return self.reply(404, {})
            return self.reply(200, {"skill": skill, "frontmatter": {"name": "fixture-tools", "enabled": True},
                       "body": "## Verified sample heading\n\nManual action only.",
                       "raw": "---\nname: fixture-tools\n---\n## Verified sample heading\n\nManual action only."})
        with self.server.store_lock:
            rows = self.server.local_kv.setdefault(instance, {
                "fixture.masked": {"key": "fixture.masked", "kind": "secret", "value": "••••abcd", "masked": True,
                                   "description": "Masked fixture entry"},
                "fixture.public": {"key": "fixture.public", "kind": "url", "value": "https://example.invalid/v1",
                                   "masked": False, "description": "Public fixture entry"}})
            key = unquote(path[1]) if len(path) == 2 else None
            if self.command == "GET":
                if query.get("reveal"):
                    return self.reply(403, {})
                if key is not None:
                    return self.reply(200, rows[key]) if key in rows else self.reply(404, {})
                q = query.get("q", [""])[0].lower()
                kind = query.get("kind", [""])[0]
                matching = [r for r in rows.values() if (not kind or r["kind"] == kind)
                            and (q in r["key"].lower() or q in r["description"].lower())]
                return self.reply(200, {"entries": matching, "total": len(matching)})
            if self.command == "DELETE" and key in rows:
                rows.pop(key)
                return self.reply(200, {"deleted": key})
            size = int(self.headers.get("Content-Length", 0))
            if self.command not in ("POST", "PATCH") or not 0 < size <= 8192:
                return self.reply(404, {})
            fields = json.loads(self.rfile.read(size))
            if self.command == "POST":
                new_key = fields.get("key", "")
                if not new_key or new_key in rows or not isinstance(fields.get("value"), str):
                    return self.reply(400, {})
                row = {"key": new_key, "kind": fields.get("kind") or "text", "value": fields["value"],
                       "description": fields["description"], "masked": False}
                rows[new_key] = row
                return self.reply(201, row)
            if key not in rows:
                return self.reply(404, {})
            if key == "fixture.masked" and ("value" in fields or fields.get("kind") != "secret"):
                return self.reply(400, {"detail": "An untouched masked value must be omitted"})
            row = rows[key]
            new_key = fields.pop("new_key", key)
            if new_key != key and new_key in rows:
                return self.reply(409, {})
            row.update({k: v for k, v in fields.items() if k != "kind" or v})
            row["key"] = new_key
            rows.pop(key)
            rows[new_key] = row
            return self.reply(200, row)

    def stream(self, chat):
        with chat.condition:
            cursor = len(chat.frames)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def send(frame):
            self.wfile.write(b"data: " + json.dumps(frame).encode() + b"\n\n")

        try:
            self.wfile.write(b": connected\n\n")
            # Stable uuid so reconnects update one row instead of stacking a
            # fresh "Live channel ready" on every drop.
            if chat.announce_ready:
                send({"type": "jsonl", "events": [dict(chat.turn("assistant", "Live channel ready"),
                                                       uuid="live-channel-ready")]})
            if chat.replying:
                send({"type": "sdk_busy", "busy": True, "phase": "tool"})
            with chat.condition:
                for pending in [*chat.permission_requests.values(), *chat.pi_requests.values()]:
                    send(pending)
            self.wfile.flush()
            while True:
                with chat.condition:
                    chat.condition.wait_for(lambda: len(chat.frames) > cursor or chat.drop_streams, timeout=1)
                    if chat.drop_streams and len(chat.frames) <= cursor:
                        return
                    frames = chat.frames[cursor:]
                    cursor += len(frames)
                if not frames:
                    self.wfile.write(b": heartbeat\n\n")
                for frame in frames:
                    send(frame)
                self.wfile.flush()
        except OSError:
            pass

    def write_chat(self):
        if self.sentinel_fixture():
            return
        if self.home_mail_fixture():
            return
        if self.notebook_fixture():
            return
        if self.executor_lock_route():
            return
        request = urlsplit(self.path)
        if request.path.startswith("/executor-lock-test-") and request.path.endswith("/plugins/web-fixture/data"):
            if self.command != "POST" or self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(403, {})
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if payload != {"check": "native bridge"}: return self.reply(400, {})
            data = b"POST OK"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        chats, path, _, instance = self.route()
        token = "simulator-blue" if instance == "/blue" else "simulator-only"
        authorization = self.headers.get("Authorization")
        # Explicit local fixture variant for the optional-token saved profile.
        optional_profile_message = (
            instance.startswith("/test-relaunch-no-token-") and authorization is None
            and self.command == "POST" and path == ["claudes", "sample", "sdk", "message"]
        )
        if authorization != "Bearer " + token and not optional_profile_message:
            return self.reply(403, {})
        if instance.startswith("/admin-auth-test-") and path in (["settings", "unlock"], ["executors", "unlock"]):
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = "fixture-saved-admin" if path[0] == "settings" else "fixture-saved-executors"
            if payload != {"password": expected} or self.headers.get("X-Settings-Token") or self.headers.get("X-Tab-Token"):
                return self.reply(401, {})
            return self.reply(200, {"token": "fixture-admin-session" if path[0] == "settings" else "fixture-executors-session"})
        if path[:1] == ["kv"]:
            return self.local_catalog(path, {}, instance)
        if path == ["todos", "settings"] and self.command == "PUT":
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if set(payload) != {"max_concurrent"} or not isinstance(payload["max_concurrent"], int) or not 1 <= payload["max_concurrent"] <= 20:
                return self.reply(400, {"detail": "Expected one concurrency field"})
            with self.server.store_lock:
                self.server.__dict__.setdefault("todo_limits", {})[instance] = payload["max_concurrent"]
            return self.reply(200, {"max_concurrent": payload["max_concurrent"], "default_budget_usd": 5})
        if self.command == "POST" and path in (["todos", "todo-waiting", "cancel"], ["todos", "todo-waiting", "resume"]):
            action = path[-1]
            with self.server.store_lock:
                edits = self.server.__dict__.setdefault("todo_edits", {})
                row = edits.setdefault((instance, path[1]), {"id": path[1], "title": "Waiting Todo",
                    "body": "Waiting Todo detail fetched", "status": "waiting_user"})
                allowed = {"pending", "running"} if action == "cancel" else {"waiting_user", "failed", "done", "cancelled"}
                if row["status"] not in allowed:
                    return self.reply(409, {})
                row.update(status="cancelled" if action == "cancel" else "pending", updated_at=time.time())
                return self.reply(200, {"ok": True})
        if path == ["todos", "todo-waiting"] and self.command == "PATCH":
            payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if not payload or set(payload) - {"title", "body", "priority"}:
                return self.reply(400, {"detail": "Expected sparse Todo edit"})
            with self.server.store_lock:
                edits = self.server.__dict__.setdefault("todo_edits", {})
                row = edits.setdefault((instance, path[1]), {"id": path[1], "title": "Waiting Todo",
                    "body": "Waiting Todo detail fetched", "status": "waiting_user"})
                row.update(payload, updated_at=time.time())
            return self.reply(200, row)
        if self.command == "POST" and path == ["todos", "todo-waiting", "questions", "tidy"]:
            with self.server.store_lock:
                rows = getattr(self.server, "todo_questions", {}).get((instance, path[1]), [])
                if not any(row["status"] == "answered" for row in rows):
                    return self.reply(400, {})
                counts = self.server.__dict__.setdefault("todo_tidy_counts", {})
                counts[instance] = counts.get(instance, 0) + 1
                content = "# Summary\n\nFixture discussion consolidated."
                doc = {"path": "shared/discussion-tidy.md", "size": len(content), "text": content, "truncated": False}
                self.server.__dict__.setdefault("todo_summaries", {})[instance] = doc
            return self.reply(200, {"ok": True, "path": doc["path"], "size": doc["size"], "cost_usd": 0.01})
        if self.command == "POST" and path in (["todos", "todo-waiting", "questions"], ["todos", "todo-waiting", "fixture-answer"]):
            with self.server.store_lock:
                store = self.server.__dict__.setdefault("todo_questions", {})
                questions = store.setdefault((instance, path[1]), [])
                if path[-1] == "fixture-answer":
                    for entry in questions:
                        entry.update(answer="The fixture confirmed the next step.", status="answered", answered_at=time.time())
                    return self.reply(200, {"answered": len(questions)})
                incoming = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                if set(incoming) != {"question"} or not incoming["question"].strip():
                    return self.reply(400, {"detail": "Expected question"})
                entry = {"id": len(questions)+1, "todo_id": path[1], "question": incoming["question"],
                         "answer": None, "status": "pending", "created_at": time.time()}
                questions.append(entry)
                return self.reply(200, entry)
        if self.command == "POST" and path == ["tasks", "job-working", "archive"]:
            query = parse_qs(urlsplit(self.path).query)
            if query not in ({"archived": ["true"]}, {"archived": ["false"]}) or int(self.headers.get("Content-Length", 0)):
                return self.reply(400, {})
            target = query["archived"] == ["true"]
            with self.server.store_lock:
                archive_states = self.server.__dict__.setdefault("task_archives", {})
                key = (instance, path[1])
                if archive_states.get(key, False) == target:
                    return self.reply(409, {"detail": "A duplicate/archive without confirmation was sent"})
                archive_states[key] = target
            return self.reply(200, {"id": path[1], "type": "bg-runner", "name": "Other work",
                                    "status": "running", "updated_at": 100, "progress": 40,
                                    "archived": target, "metadata": {"parent_sid": "working"}})
        if self.command == "POST" and path in (["tasks", "job-working", "feedbacks"], ["tasks", "job-working", "fixture-ack"]):
            with self.server.store_lock:
                storage = self.server.__dict__.setdefault("task_feedbacks", {})
                feedback = storage.setdefault((instance, path[1]), [])
                if path[-1] == "fixture-ack":
                    for row in feedback:
                        row["acked_at"] = time.time()
                    return self.reply(200, {"acknowledged": len(feedback)})
                incoming = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                if incoming.get("action") not in {"pause", "note", "cancel", "resume", "retry"} or incoming.get("payload") != {}:
                    return self.reply(400, {"detail": "Wrong feedback payload"})
                row = {"id": len(feedback) + 1, "task_id": path[1], "action": incoming["action"],
                       "note": incoming.get("note", ""), "created_at": time.time(), "acked_at": None}
                feedback.append(row)
                return self.reply(200, row)
        if self.command == "POST" and path in (["claudes"], ["claudes", "import"]):
            size = int(self.headers.get("Content-Length", 0))
            options = json.loads(self.rfile.read(size))
            if options.get("group_id") != "alpha" or options.get("model") != "harbor[1m]" or options.get("env_profile") != "Lab fixture":
                return self.reply(400, {"detail": "Wrong new-session options"})
            if options.get("title"):
                return self.reply(400, {"detail": "Expected a blank title"})
            created = Chat("created")
            if instance.endswith("000000000113"):
                created.running = False
                created.turns = []
            created.title = "Untitled session"
            created.group_id = options.get("group_id")
            created.model = options.get("model", "")
            chats[created.sid] = created
            return self.reply(201, created.state())
        if len(path) < 2 or path[0] != "claudes" or path[1] not in chats:
            return self.reply(404, {})
        chat = chats[path[1]]
        if self.command == "POST" and chat.sid == "pi-question" and path[2:] == ["runner", "ui-answer"]:
            size = int(self.headers.get("Content-Length", 0))
            fields = json.loads(self.rfile.read(size))
            identifier = fields.get("id")
            with chat.condition:
                if identifier not in chat.pi_requests:
                    return self.reply(200, {"ok": False})
                if identifier == "pi-format" and fields == {"id": "pi-format", "value": "CSV"}:
                    pending = {"type": "runner_ui_request", "id": "pi-confirm", "method": "confirm",
                               "title": "Confirm the fixture selection"}
                    chat.pi_requests.pop(identifier)
                    chat.pi_requests["pi-confirm"] = pending
                    chat.frames.append(pending)
                elif identifier == "pi-confirm" and fields == {"id": "pi-confirm", "confirmed": False}:
                    chat.pi_requests.pop(identifier)
                    result = chat.turn("assistant", "Pi fixture accepted CSV and No.")
                    chat.turns.append(result)
                    chat.frames.append({"type": "jsonl", "events": [result]})
                else:
                    return self.reply(400, {"detail": "Wrong Pi fixture response"})
                chat.condition.notify_all()
            return self.reply(200, {"ok": True})
        if self.command == "POST" and chat.sid.startswith("permission-") and path[2:] == ["sdk", "answer"]:
            size = int(self.headers.get("Content-Length", 0))
            fields = json.loads(self.rfile.read(size))
            expected = {
                "permission-plan": {"tool_use_id": "fixture-plan", "behavior": "allow", "mode": "default"},
                "permission-tool": {"tool_use_id": "fixture-permission", "behavior": "deny", "content": "The user denied this tool request."},
                "permission-question": {"tool_use_id": "fixture-question", "behavior": "deny", "content": "Output: Details"},
            }[chat.sid]
            if fields != expected:
                return self.reply(400, {"detail": "Wrong fixture response"})
            with chat.condition:
                key = fields["tool_use_id"]
                if not chat.permission_requests.pop(key, None):
                    return self.reply(200, {"ok": False})
                result = chat.turn("user", [{"type": "tool_result", "tool_use_id": key,
                                             "content": "Response received by fixture."}])
                chat.turns.append(result)
                chat.frames.append({"type": "jsonl", "events": [result]})
                chat.condition.notify_all()
            return self.reply(200, {"ok": True})
        if self.command == "POST" and chat.sid == "working" and path[2:] == ["test-drain-queue"]:
            with chat.condition:
                chat.replying = False
                chat.frames.append({"type": "sdk_busy", "busy": False})
                pending, chat.queue = chat.queue, []
                for message in pending:
                    chat.receive(message)
                chat.condition.notify_all()
            return self.reply(200, {"ok": True})
        if self.command == "POST" and chat.sid == "working" and path[2:] == ["test-finish-session"]:
            with chat.condition:
                chat.replying = False
                chat.condition.notify_all()
            return self.reply(200, {"ok": True})
        if self.command == "POST" and chat.sid == "reading" and path[2:] == ["test-live-update"]:
            def external_update():
                with chat.condition:
                    chat.replying = True
                    chat.frames.extend([{"type": "sdk_busy", "busy": True, "phase": "responding"},
                                        {"type": "sdk_assistant_delta", "text": "External update: progress received. "}])
                    chat.condition.notify_all()
                time.sleep(1)
                with chat.condition:
                    chat.frames.append({"type": "sdk_assistant_delta", "text": "The conversation stays put."})
                    chat.condition.notify_all()
                time.sleep(2)
                with chat.condition:
                    turn = chat.turn("assistant", "External update: progress received. The conversation stays put.")
                    chat.turns.append(turn)
                    chat.replying = False
                    chat.frames.extend([{"type": "sdk_turn_done"}, {"type": "jsonl", "events": [turn]},
                                        {"type": "sdk_busy", "busy": False}])
                    chat.condition.notify_all()
            threading.Thread(target=external_update, daemon=True).start()
            return self.reply(200, {"ok": True})
        if self.command == "DELETE" and len(path) == 4 and path[2] == "pins":
            with chat.condition:
                chat.pins.pop(path[3], None)
            return self.reply(200, {"ok": True})
        if self.command == "DELETE" and path[2:3] == ["queue"]:
            with chat.condition:
                if path[2:] == ["queue"]:
                    chat.queue.clear()
                    return self.reply(200, {"ok": True, "count": 0})
                if path[2:] == ["queue", "last"] and chat.queue:
                    message = chat.queue.pop()
                    return self.reply(200, {"ok": True, "message": message, "count": len(chat.queue)})
                return self.reply(404, {"detail": "queue is empty"})
        length = int(self.headers.get("Content-Length", 0))
        if not 0 < length <= 8192:
            return self.reply(400, {})
        body = self.rfile.read(length)
        if self.command == "POST" and path[2:] == ["upload-image"]:
            header = ("Content-Type: " + self.headers["Content-Type"] + "\r\n\r\n").encode()
            parts = list(BytesParser(policy=default).parsebytes(header + body).iter_parts())
            if len(parts) != 1 or parts[0].get_param("name", header="content-disposition") != "file":
                return self.reply(400, {})
            if chat.sid == "image-chat" and parts[0].get_filename() == "test-photo.png":
                if parts[0].get_payload(decode=True) != CHAT_PHOTO_FIXTURE:
                    return self.reply(400, {})
                return self.reply(200, {"path": "./uploads/test-photo.png", "size": len(CHAT_PHOTO_FIXTURE)})
            if parts[0].get_payload(decode=True) != b"two synthetic notes" or parts[0].get_filename() != "notes.txt":
                return self.reply(400, {})
            return self.reply(200, {"path": "./uploads/test-notes.txt", "size": len(b"two synthetic notes")})
        payload = json.loads(body)
        with chat.condition:
            if self.command == "POST" and path[2:] == ["sdk", "set-effort"]:
                if chat.replying or not chat.running:
                    return self.reply(200, {"ok": False, "needs_resume": True})
                effort = payload.get("effort")
                if effort not in ("", "low", "medium", "high", "xhigh", "max"):
                    return self.reply(400, {"detail": "Invalid effort"})
                chat.effort = effort
                return self.reply(200, {"ok": True, "effort": effort})
            if self.command == "POST" and path[2:] == ["sdk", "set-thinking"]:
                if chat.replying or not chat.running:
                    return self.reply(200, {"ok": False, "needs_resume": True})
                if "max_thinking_tokens" not in payload:
                    return self.reply(400, {"detail": "Expected explicit thinking key"})
                budget = payload["max_thinking_tokens"]
                if budget is not None and (type(budget) is not int or budget < 0):
                    return self.reply(400, {"detail": "Invalid thinking budget"})
                chat.max_thinking = "" if budget is None else str(budget)
                return self.reply(200, {"ok": True, "max_thinking_tokens": budget})
            if self.command == "POST" and chat.sid == "fork-recovery" and path[2:] == ["spawn-subagent"]:
                if payload != {"fork_from_sid": chat.sid, "fork_up_to_message_id": chat.turns[0]["uuid"],
                               "prompt": "[mode:ask] Why?", "title": "Ask: Why?", "inject_result": False}:
                    return self.reply(400, {"detail": "invalid fork point or prompt"})
                if chat.fork_executor:
                    chat.fork_rejected = True
                    return self.reply(400, {"detail": "fork-seeded subagent cannot run on a remote executor"})
                snap = {"id": 32, "parent_sid": chat.sid, "status": "done", "title": "Ask fixture",
                        "runner": "sdk", "final_summary": "Independent answer fixture"}
                chat.test_workers[32] = snap
                return self.reply(202, snap)
            if self.command == "PATCH" and chat.sid == "fork-recovery" and path[2:] == [] and "subagent_executor_pref" in payload:
                if not chat.fork_rejected or payload != {"subagent_executor_pref": ""}:
                    return self.reply(400, {"detail": "Unexpected executor change"})
                chat.fork_executor = ""
                return self.reply(200, chat.state())
            if self.command == "POST" and chat.sid == "working" and path[2:] == ["spawn-subagent"]:
                if (payload.get("fork_from_sid") != chat.sid or payload.get("inject_result") is not True
                        or payload.get("fork_up_to_message_id") != chat.turns[-1].get("uuid")
                        or payload.get("prompt") != "Branch this draft"):
                    return self.reply(400, {"detail": "Invalid fork point or draft"})
                snap = {"id": 31, "parent_sid": chat.sid, "status": "done", "title": "Branch worker fixture",
                        "runner": "sdk", "final_summary": "Branch finished independently"}
                chat.test_workers[31] = snap
                return self.reply(202, snap)
            if self.command == "POST" and chat.sid == "working" and path[2:] == ["subagents", "31", "send"]:
                if 31 not in chat.test_workers or payload.get("text") != "Continue the branch":
                    return self.reply(400, {"detail": "Incorrect follow-up payload"})
                snap = dict(chat.test_workers[31], final_summary="Branch followed up successfully")
                chat.test_workers[31] = snap
                return self.reply(200, snap)
            if self.command == "POST" and path[2:] == ["queue"]:
                msg = payload.get("message", "").strip()
                if not msg:
                    return self.reply(400, {})
                chat.queue.append(msg)
                return self.reply(200, {"count": len(chat.queue), "queue": chat.queue})
            if self.command == "POST" and path[2:] == ["pins"]:
                chat.pins[payload["uuid"]] = payload
                return self.reply(201, {"ok": True})
            if self.command == "POST" and path[2:] == ["interrupt"]:
                chat.replying = False
                chat.frames.append({"type": "sdk_busy", "busy": False})
                chat.condition.notify_all()
                return self.reply(200, {"ok": True, "runner": chat.runner})
            if self.command == "POST" and path[2:] == ["sdk", "message"]:
                message = payload.get("text", "")
                if message == "fixture accepted before response was lost":
                    # Canonical history is the only evidence of receipt for this case.
                    chat.turns.append(chat.turn("user", message))
                    return self.reply(503, {})
                if message == "fixture server retry":
                    chat.turns.append(chat.turn("user", message))
                    chat.replying = True
                    chat.frames.append({"type": "sdk_retry", "retry": {
                        "active": True, "source": "codex", "state": "retrying",
                        "http_status": 429, "attempt": 2, "max_attempts": 10, "retry_in_ms": 6500
                    }})
                    chat.condition.notify_all()
                    def finish_native_retry():
                        time.sleep(6.5)
                        with chat.condition:
                            chat.replying = False
                            answer = chat.turn("assistant", "Runner retry finished")
                            chat.turns.append(answer)
                            chat.frames.extend([{"type": "sdk_retry", "retry": {"active": False, "state": "resolved"}},
                                                {"type": "jsonl", "events": [answer]},
                                                {"type": "sdk_busy", "busy": False}])
                            chat.condition.notify_all()
                    threading.Thread(target=finish_native_retry, daemon=True).start()
                    return self.reply(200, {"ok": True})
            if chat.replying:
                return self.reply(409, {})
            if self.command == "PATCH" and path[2:] == [] and not chat.running:
                chat.model = payload["model"]
                return self.reply(200, chat.state())
            if self.command != "POST" or not chat.running:
                return self.reply(400, {})
            if path[2:] == ["sdk", "set-model"]:
                chat.model = payload["model"]
            elif path[2:] == ["sdk", "message"]:
                if chat.script == "fail-always":
                    return self.reply(500, {"ok": False})
                if chat.script == "fail-once" and not chat.failed_once:
                    chat.failed_once = True
                    return self.reply(500, {"ok": False})
                chat.receive(payload["text"])
            else:
                return self.reply(404, {})
        self.reply(200, {"ok": True})

    do_POST = write_chat
    do_PATCH = write_chat
    do_PUT = write_chat
    do_DELETE = write_chat


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("certificate", nargs="?",
                        help="PEM certificate; omit both paths for plain-HTTP protocol checks")
    parser.add_argument("key", nargs="?")
    parser.add_argument("--port", type=int, default=18443)
    args = parser.parse_args()
    if bool(args.certificate) != bool(args.key):
        parser.error("provide both certificate and key, or neither")
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.instances = {}
    server.local_kv = {}
    server.task_feedbacks = {}
    server.store_lock = threading.Lock()
    if args.certificate:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(args.certificate, args.key)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
