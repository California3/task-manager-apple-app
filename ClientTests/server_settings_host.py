"""Loopback-only Server Settings read and synthetic unlock fixture."""
import json
import ssl
import sys
import threading
from urllib.parse import urlsplit
from chat_host import ThreadingHTTPServer
from gallery_host import GalleryHandler


class SettingsHandler(GalleryHandler):
    def do_GET(self):
        if urlsplit(self.path).path.partition("/api/")[2] == "settings":
            if self.headers.get("X-Settings-Token") != "fixture-settings":
                return self.reply(401, {})
            return self.reply(200, {"items": [
                {"name": "TM_PORT", "group": "Server", "type": "int", "value": "8877", "default": "7729", "source": "file", "set": True},
                {"name": "TM_WIKI_INJECT_MAX_CHARS", "group": "Wiki", "type": "int", "value": "2100", "default": "2000", "source": "env", "set": True},
                {"name": "TM_WIKI_INJECT_MAX_PAGES", "group": "Wiki", "type": "int", "value": "", "default": "5", "source": "default", "set": False},
                {"name": "TM_WIKI_INJECT", "group": "Wiki", "type": "bool", "value": "1", "default": True, "source": "default", "set": False},
                {"name": "TM_GITHUB_TOKEN", "group": "Wiki", "type": "str", "value": "EXAMPLE_MUST_NOT_APPEAR", "default": "REDACT_THIS_TOO", "source": "env", "set": True},
                {"name": "TM_CLOUDML_LIST_PAGE_SIZE", "group": "CloudML", "type": "int", "value": "100", "default": "100", "source": "file", "set": True},
                {"name": "TM_METRICS_PAGE_SIZE", "group": "Metrics", "type": "int", "value": "30", "default": "30", "source": "file", "set": True},
            ]})
        return super().do_GET()

    def do_POST(self):
        if urlsplit(self.path).path.partition("/api/")[2] == "settings/unlock":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body == {"password": "fixture-admin"}:
                return self.reply(200, {"token": "fixture-settings"})
            return self.reply(401, {})
        return super().do_POST()


if __name__ == "__main__":
    plaintext = sys.argv[1:] == ["--http"]
    server = ThreadingHTTPServer(("127.0.0.1", 18474 if plaintext else 18473), SettingsHandler)
    server.instances = {}
    server.local_kv = {}
    server.store_lock = threading.Lock()
    server.plugin_running = True
    if not plaintext:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*sys.argv[1:3])
        server.socket = context.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
