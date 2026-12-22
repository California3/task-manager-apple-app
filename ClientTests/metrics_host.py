"""Local-only fixture for the native Metrics grid."""
import copy
import json
import ssl
import sys
import threading
from chat_host import Handler, ThreadingHTTPServer


class MetricsHandler(Handler):
    sheet = {
        "id": "quality", "name": "Fixture Quality", "description": "Synthetic results",
        "row_count": 2, "columns": [
            {"key": "label", "label": "Language", "type": "text"},
            {"key": "coverage", "label": "Coverage", "type": "number"},
        ],
    }
    columns_seed = {
        "id": "quality", "name": "Fixture Quality", "description": "Synthetic results",
        "row_count": 2, "columns": [
            {"key": "label", "label": "Language", "type": "text", "color": "#223344"},
            {"key": "coverage", "label": "Coverage", "type": "number"},
        ],
        "view": {"sort": {"key": "coverage", "dir": "desc"}, "external_option": "untouched"},
    }
    rows = [
        {"id": 1, "sheet_id": "quality", "data": {"label": "German", "coverage": 99.2}, "note": "Fixture note"},
        {"id": 2, "sheet_id": "quality", "data": {"label": "French", "coverage": 82.3}},
    ]

    extremes = {
        "id": "extremes", "name": "Fixture Extrema", "description": "",
        "row_count": 7, "columns": [
            {"key": "series", "label": "Series", "hidden": True},
            {"key": "score", "label": "Score", "type": "number", "highlight": "extremes"},
        ],
        "view": {"split_by": "series", "top_k": 4},
    }

    def do_GET(self):
        _, route, _, _ = self.route()
        if not route or route[0] != "metrics":
            return super().do_GET()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        if self.server.extrema and route == ["metrics", "sheets"]:
            return self.reply(200, {"sheets": [self.extremes]})
        if self.server.extrema and route == ["metrics", "sheets", "extremes"]:
            values = [("Alpha", "99%"), ("Alpha", 99), ("Alpha", "81%"),
                      ("Alpha", "n/a"), ("Alpha", "1,000%"), ("Beta", 30), ("Beta", 10)]
            rows = [{"id": i, "sheet_id": "extremes", "data": {"series": g, "score": v}}
                    for i, (g, v) in enumerate(values, 1)]
            print("Metrics extrema read", flush=True)
            return self.reply(200, {"sheet": self.extremes, "rows": rows})
        if route == ["metrics", "sheets"]:
            return self.reply(200, {"sheets": [self.server.metric_sheet] + self.server.imported_sheets})
        if route == ["metrics", "sheets", "quality"]:
            with self.server.store_lock:
                rows = self.server.metric_rows[:]
                sheet = copy.deepcopy(self.server.metric_sheet)
            print("Metrics order read", [row["id"] for row in rows], flush=True)
            return self.reply(200, {"sheet": sheet, "rows": rows})
        return self.reply(404, {})


    def do_PATCH(self):
        _, route, _, _ = self.route()
        if route != ["metrics", "sheets", "quality"] or not self.server.column_edit:
            return super().do_PATCH()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        print("Metrics column write", body, flush=True)
        expected = {"columns": [
            {"key": "label", "label": "Language", "type": "text", "color": "#223344"},
            {"key": "coverage", "label": "Coverage", "type": "number", "highlight": "max"},
            {"key": "column_3", "label": "Notes"},
        ]}
        with self.server.store_lock:
            if body != expected or self.server.metric_sheet != self.columns_seed:
                return self.reply(422, {})
            self.server.metric_sheet["columns"] = body["columns"]
            return self.reply(200, self.server.metric_sheet)

    def do_POST(self):
        _, route, _, _ = self.route()
        if route == ["metrics", "sheets", "quality", "rows", "reorder"]:
            if self.headers.get("Authorization") != "Bearer simulator-only":
                return self.reply(401, {})
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            print("Metrics order write", body, flush=True)
            with self.server.store_lock:
                if body != {"ids": [2, 1]} or [row["id"] for row in self.server.metric_rows] != [1, 2]:
                    return self.reply(422, {})
                self.server.metric_rows.reverse()
            return self.reply(200, {"reordered": len(body["ids"])})
        if route != ["metrics", "sheets", "import"]:
            return super().do_POST()
        if self.headers.get("Authorization") != "Bearer simulator-only":
            return self.reply(401, {})
        from urllib.parse import parse_qs, urlsplit
        query = parse_qs(urlsplit(self.path).query)
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        print("Metrics import", query, body, flush=True)
        if (query != {"format": ["json"], "name": ["Fixture Imported"]} or self.server.imported_sheets
                or body != {"columns": [{"key": "column_1", "label": "Language"}],
                            "rows": [["German"], ["French"]]}):
            return self.reply(422, {})
        sheet = {"id": "imported", "name": query["name"][0], "description": "",
                 "row_count": len(body["rows"]), "columns": body["columns"]}
        self.server.imported_sheets.append(sheet)
        return self.reply(201, {"sheet": sheet, "imported_rows": 2, "imported_columns": 1})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 18453), MetricsHandler)
    server.instances = {}
    server.extrema = "--extrema" in sys.argv[1:]
    server.store_lock = threading.Lock()
    server.imported_sheets = []
    server.metric_rows = MetricsHandler.rows[:]
    server.column_edit = "--column-edit" in sys.argv[1:]
    server.metric_sheet = copy.deepcopy(MetricsHandler.columns_seed if server.column_edit else MetricsHandler.sheet)
    if "--http" not in sys.argv[1:]:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(*sys.argv[1:3])
        server.socket = tls.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
