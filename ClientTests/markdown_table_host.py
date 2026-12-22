"""Synthetic only; visual table fixture with no upstream service."""
import ssl
import sys
import threading
from wiki_host import WikiHandler, ThreadingHTTPServer

BODY = """# Sprint metrics

| Owner | Count | Change | Phase | Details |
| --- | ---: | ---: | :---: | --- |
| Lin | 1,248 | +12.5% | Ready | [Release notes](https://example.invalid) |
| Mei | 83 | −2.8% | Running | Small-batch trial for the regional workspace |
| Qiao | 1,024 | +4% | Done | No extra notes |

| 程序 | 数量 | 金额 | 描述 |
| --- | --- | ---: | --- |
| 批次 A | 2,048 | ¥1,024.50 | 两个站点完成了检查和交叉验证 |
| 批次 B | 12 | ¥34.90 | 待复核 |
"""
WikiHandler.pages["table-design"] = dict(id="table-design", title="Table design fixture", content=BODY, updated_at=1)
server = ThreadingHTTPServer(("127.0.0.1", 18448), WikiHandler)
server.instances = {}
server.store_lock = threading.Lock()
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(*sys.argv[1:3])
server.socket = tls.wrap_socket(server.socket, server_side=True)
server.serve_forever()
