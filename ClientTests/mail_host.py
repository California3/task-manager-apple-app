"""Loopback fixture for Mail UI; accepts --http or a TLS cert and key."""
import json
import ssl
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit
from chat_host import Handler, ThreadingHTTPServer


class MailHandler(Handler):
    row = {"id": "41:6", "subject": "Fixture weekly report", "from_name": "Fixture Sender",
           "from": "sender@example.invalid", "datetime_received": time.time() - 600,
           "is_read": False, "has_attachments": True, "body_preview": "The weekly report is ready to review."}
    second_row = {"id": "41:6", "subject": "Fixture archive digest", "from_name": "Archive Sender",
                  "from": "archive@example.invalid", "datetime_received": time.time() - 900,
                  "is_read": True, "has_attachments": False, "body_preview": "Notes from the archive."}

    ai_tools = [dict(id="fixture-summary", name="Summarize report", icon="✨", model="light", runner="",
                     prompt="Summarize the supplied text only.", enabled=True, budget_usd="0.05",
                     timeout_secs=120, position=0, created_at=100, updated_at=100),
                dict(id="fixture-receipt", name="Unconfirmed receipt", icon="✨", model="light", runner="",
                     prompt="Summarize the supplied text only.", enabled=True, budget_usd="0.05",
                     timeout_secs=120, position=1, created_at=100, updated_at=100),
                dict(id="fixture-disabled", name="Disabled AI", icon="✨", model="light", runner="",
                     prompt="Do not invoke.", enabled=False, budget_usd="0.05", timeout_secs=120,
                     position=2, created_at=100, updated_at=100)]

    def do_GET(self):
        parsed = urlsplit(self.path)
        if parsed.path == "/tracking-probe":
            print("FAIL: a message attempted to load a passive resource", flush=True)
            return self.reply(410, {})
        if "/api/mails/" not in parsed.path:
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        resource = parsed.path.split("/api/mails/", 1)[1]
        if resource == "ai-tools":
            return self.reply(200, {"tools": self.ai_tools})
        if resource == "accounts":
            accounts = [] if self.server.empty_accounts else [self.server.account, self.archive_account]
            return self.reply(200, {"accounts": [r for r in accounts + list(self.server.new_accounts.values()) if r["id"] not in self.server.removed_accounts]})
        if resource.startswith("accounts/") and resource.split("/")[1] in self.server.removed_accounts:
            return self.reply(404, {})
        if resource == "accounts/new-fixture" and "new-fixture" in self.server.new_accounts:
            return self.reply(200, self.server.new_accounts["new-fixture"])
        if resource == "accounts/fixture":
            return self.reply(200, self.server.account)
        if resource == "accounts/archive":
            return self.reply(200, self.archive_account)
        if resource == "webhook-endpoints":
            return self.reply(200, {"endpoints": [r for r in [self.server.endpoint] + self.server.new_endpoints if r["id"] not in self.server.removed_endpoints]})
        if resource == "rules/inactive/webhooks":
            return self.reply(200, {"webhooks": [r for r in [self.server.binding] + self.server.new_bindings if r["id"] not in self.server.removed_bindings]})
        if resource == "rules" or resource in ("accounts/fixture/rules", "accounts/archive/rules"):
            rules = [{"id": "weekly", "account_id": "fixture", "name": "Weekly Rule",
                      "enabled": True, "subject_contains": "weekly"},
                     dict(self.server.rule_edits.get("inactive", self.inactive_rule))] + list(self.server.created_rules)
            if self.server.removed_bindings:
                rules[1]["webhook_count"] = len([r for r in [self.server.binding] + self.server.new_bindings
                                                 if r["id"] not in self.server.removed_bindings])
            rows = [r for r in rules if r["id"] not in self.server.removed_rules
                    and r["account_id"] not in self.server.removed_accounts
                    and (resource == "rules" or resource.split("/")[1] == r["account_id"])]
            return self.reply(200, {"rules": rows})
        if resource in ("accounts/fixture/messages", "accounts/archive/messages"):
            query = parse_qs(parsed.query)
            row = self.row if "/fixture/" in resource else self.second_row
            match = query.get("subject", [""])[0].lower() in row["subject"].lower()
            return self.reply(200, {"messages": [row] if match else []})
        return self.reply(404, {})

    fixture_account = {"id": "fixture", "name": "Fixture Account", "email": "fixture@example.invalid",
                       "protocol": "imap", "imap_host": "mail.example.invalid", "imap_port": 993,
                       "imap_username": "fixture", "imap_security": "ssl", "ews_url": "",
                       "ews_username": "", "has_password": True, "updated_at": 100}
    archive_account = {"id": "archive", "name": "Archive Account", "email": "archive@example.invalid",
                       "protocol": "imap", "imap_host": "archive.example.invalid", "imap_port": 993,
                       "imap_username": "archive", "imap_security": "ssl", "ews_url": "",
                       "ews_username": "", "has_password": False, "updated_at": 100}
    fixture_endpoint = {"id": "fixture-endpoint", "alias": "Original Destination",
                        "url": "https://hooks.example.invalid/test-only?token=hidden-fixture",
                        "headers_json": {"Authorization": "synthetic-protected-value"}, "clear_markdown": False,
                        "render_markdown": False, "updated_at": 100}
    fixture_binding = dict(fixture_endpoint, id="fixture-binding", alias="Original Linked Webhook",
                           rule_id="inactive", enabled=True, send_raw=True, ai_tool_ids=[], group_by="off",
                           pending_count=0, group_action="raw", group_ai_tool_id="")

    inactive_rule = {"id": "inactive", "account_id": "fixture", "name": "Inactive Rule",
                     "enabled": False, "from_addr": "inactive@example.invalid", "time_range": "2d",
                     "webhook_count": 2, "updated_at": 100}

    def do_PATCH(self):
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        configured_edits = {
            "accounts/fixture": ("account", {"name": "Renamed Fixture"}),
            "webhook-endpoints/fixture-endpoint": ("endpoint", {"alias": "Renamed Destination"}),
            "rule-webhooks/fixture-binding": ("binding", {"alias": "Renamed Linked Webhook"}),
        }
        path = urlsplit(self.path).path.split("/api/mails/", 1)[-1]
        if path in configured_edits:
            config, expected = configured_edits[path]
            print(config, "patch:", sorted(body.keys()), flush=True)
            previous = getattr(self.server, config)
            if body != expected or previous["updated_at"] != 100:
                return self.reply(422, {})
            updated = dict(previous, **body, updated_at=101)
            setattr(self.server, config, updated)
            return self.reply(200, updated)
        if path != "rules/inactive":
            return self.reply(404, {})
        print("Mail rule patch:", json.dumps(body, sort_keys=True), flush=True)
        if body != {"subject_contains": "Weekly check", "enabled": True} or self.server.rule_edits:
            return self.reply(422, {})
        row = dict(self.inactive_rule, **body, updated_at=101)
        self.server.rule_edits[row["id"]] = row
        return self.reply(200, {k: v for k, v in row.items() if k != "webhook_count"})

    def do_DELETE(self):
        resource = urlsplit(self.path).path.split("/api/mails/", 1)[-1]
        routes = {
            "accounts/archive": (self.server.removed_accounts, "archive", {"deleted": "archive"}),
            "rules/inactive": (self.server.removed_rules, "inactive", {"deleted": "inactive"}),
            "webhook-endpoints/fixture-endpoint": (self.server.removed_endpoints, "fixture-endpoint", {"ok": True}),
            "rule-webhooks/fixture-binding": (self.server.removed_bindings, "fixture-binding", {"deleted": "fixture-binding"})
        }
        if resource not in routes:
            return self.reply(404, {})
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        removed, identity, receipt = routes[resource]
        if identity in removed:
            return self.reply(409, {})
        if self.server.reject_rule_deletion and resource == "rules/inactive":
            print("Mail fixture refused rule deletion before dispatch", flush=True)
            return self.reply(409, {})
        removed.add(identity)
        print("Mail fixture removed", resource, flush=True)
        return self.reply(200, receipt)

    def do_POST(self):
        resource = urlsplit(self.path).path.split("/api/mails/", 1)[-1]
        if resource.startswith("ai-tools/") and resource.endswith("/run"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            expected = dict(subject=self.row["subject"], from_name=self.row["from_name"], from_addr=self.row["from"],
                            to=["fixture@example.invalid"], cc=[], attachments=["fixture.txt"],
                            body="Synthetic message body. Flattened fallback must not replace the table.")
            if payload != expected:
                print("FAIL: Unexpected AI input scope", sorted(payload), flush=True)
                return self.reply(422, {})
            tool_id = resource.split("/")[1]
            tool = next((t for t in self.ai_tools if t["id"] == tool_id and t["enabled"]), None)
            if not tool:
                return self.reply(400, {})
            print("Mail fixture AI dispatch", tool_id, flush=True)
            if tool_id == "fixture-summary":
                # Let the UI regression observe the actual centered loading state.
                time.sleep(3)
            summary = """## 邮件摘要 · Fixture AI summary

**Report ready for review.**

- First review item
- [Review details](http://127.0.0.1:18457/tracking-probe)

| 状态 | 数量 | Details | Long description | Owner |
| --- | ---: | --- | --- | --- |
| Ready | 17 | Scoped native result | Long wrap-safe detail for horizontal overflow | Fixture Owner |

![Remote image](http://127.0.0.1:18457/tracking-probe)
<img src="http://127.0.0.1:18457/tracking-probe" />
"""
            return self.reply(200, dict(result=summary,
                            tool={"id": tool_id if tool_id != "fixture-receipt" else "wrong-id", "name": tool["name"]},
                            model="fixture-model", elapsed_ms=700, truncated=False))
        if resource in ("accounts/archive/test", "webhook-endpoints/fixture-endpoint/test", "rule-webhooks/fixture-binding/test"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            print("Mail fixture synthetic test", resource, flush=True)
            if resource == "accounts/archive/test":
                return self.reply(200, {"ok": True, "protocol": "imap", "checked_at": 101, "result": {"ok": True}})
            if resource == "webhook-endpoints/fixture-endpoint/test":
                return self.reply(200, {"ok": True, "status": 200, "error": None})
            self.server.binding = dict(self.server.binding, updated_at=101)
            return self.reply(200, {"ok": False, "status": 503, "error": "synthetic protected diagnostics", "webhook": self.server.binding})
        if resource in ("webhook-endpoints", "rules/inactive/webhooks"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            is_rule = resource != "webhook-endpoints"
            alias = "New Linked Destination" if is_rule else "New Saved Destination"
            entry = self.server.new_bindings if is_rule else self.server.new_endpoints
            expected = {"alias": alias, "url": "https://hooks.example.invalid/create",
                        "clear_markdown": False, "render_markdown": False}
            if is_rule:
                expected.update(enabled=False, send_raw=True)
            print("Webhook creation fields:", sorted(body), flush=True)
            if body != expected or entry:
                return self.reply(422, {})
            webhook = dict(body, id="new-binding" if is_rule else "new-endpoint",
                           headers_json={}, updated_at=110)
            if is_rule:
                webhook["rule_id"] = "inactive"
            entry.append(webhook)
            return self.reply(201, webhook)
        if self.path.endswith("/api/mails/accounts"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            expected = ({"email": "exchange@example.invalid", "protocol": "ews"} if self.server.empty_accounts else
                        {"email": "added@example.invalid", "protocol": "imap",
                         "imap_host": "imap.example.invalid", "imap_port": 993, "imap_security": "ssl"})
            print("New account:", sorted(body.keys()), flush=True)
            if body != expected or self.server.new_accounts:
                return self.reply(422, {})
            account = dict(self.fixture_account)
            account.update(body, id="new-fixture", name="", has_password=False, updated_at=110)
            self.server.new_accounts[account["id"]] = account
            return self.reply(201, account)
        if self.path.endswith("/api/mails/accounts/fixture/rules"):
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            print("Mail rule create:", json.dumps(body, sort_keys=True), flush=True)
            expected = {"name": "Test Draft Rule", "from_addr": "", "subject_contains": "",
                        "body_contains": "", "time_range": "1m", "enabled": False}
            if body != expected or body.get("enabled") is not False or self.server.created_rules:
                return self.reply(422, {})
            rule = dict(body, id="new-disabled", account_id="fixture")
            self.server.created_rules.append(rule)
            return self.reply(201, rule)
        archive = self.path.endswith("/api/mails/accounts/archive/message")
        if not archive and not self.path.endswith("/api/mails/accounts/fixture/message"):
            return super().do_POST()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if body.get("message_id") != self.row["id"]:
            return self.reply(404, {})
        if archive:
            return self.reply(200, dict(self.second_row, body_text="Synthetic archive digest."))
        return self.reply(200, dict(self.row,
                                   to=["fixture@example.invalid"],
                                   body_text="Synthetic message body. Flattened fallback must not replace the table.",
                                   body_html=(
                                       "<p>Synthetic message body.</p>"
                                       "<table style='display:block'><tr><td><p>Summary:</p>"
                                       "<table><thead><tr><th colspan='2'>Weekly metrics</th></tr>"
                                       "<tr><th>Metric</th><th>Value</th></tr></thead>"
                                       "<tr><td>Coverage &amp; quality</td><td>99.5%</td></tr>"
                                       "</table></td></tr></table>" +
                                       (f"<img src='{self.server.fixture_scheme}://127.0.0.1:18457/tracking-probe'>") +
                                       "<script>SHOULD NOT BE SHOWN</script>"
                                       "<p>End of report.</p>"
                                   ),
                                   attachments=[{"id": "2.1", "name": "fixture.txt", "size": 69, "is_inline": False}]))


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 18457), MailHandler)
    server.instances = {}
    server.created_rules = []
    server.empty_accounts = "--empty-accounts" in sys.argv[1:]
    server.new_accounts = {}
    server.new_endpoints = []
    server.new_bindings = []
    server.rule_edits = {}
    server.removed_accounts = set()
    server.removed_rules = set()
    server.removed_bindings = set()
    server.removed_endpoints = set()
    server.reject_rule_deletion = "--reject-rule-deletion" in sys.argv[1:]
    server.account = dict(MailHandler.fixture_account)
    server.endpoint = dict(MailHandler.fixture_endpoint)
    server.binding = dict(MailHandler.fixture_binding)
    server.store_lock = threading.Lock()
    server.fixture_scheme = "http" if "--http" in sys.argv[1:] else "https"
    if server.fixture_scheme == "https":
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*sys.argv[1:3])
        server.socket = context.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
