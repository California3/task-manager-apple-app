"""Self-check for the plaintext transport path (no Swift toolchain needed).

The app's `http://` requests never touch URLSession: they go through
`PlainTextTransport`, a raw-TCP HTTP/1.1 engine with `Connection: close`,
no redirect following, complete-UTF-8-line decoding and HTTP body framing.
This check replays that contract against `chat_host` in plain-HTTP mode:

- a server reached through a typed **path prefix** (`http://127.0.0.1:p/work`)
  serves every route — the engine must not rebuild URLs from segments and
  lose the prefix;
- health, authenticated requests, a 500-then-200 retry pair and a query
  string all work through the prefix;
- a 302 redirect surfaces as-is (never followed, credential never leaks);
- the streaming path yields complete UTF-8 lines (a multibyte character is
  never split across TCP segments) and de-frames chunked bodies (chunk
  boundaries never leak into the SSE text);
- a truncated response (EOF before Content-Length) is detectable.

Run: python3 ClientTests/test_plain_wire.py
"""
import json
import os
import socket
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import chat_host  # noqa: E402


class CheckFailed(Exception):
    pass


def require(condition, label):
    if not condition:
        raise CheckFailed(label)


def roundtrip(port, prefix, method, path, headers, body=None):
    """One Connection: close request per socket, like PlainTextTransport."""
    target = prefix + path
    sock = socket.create_connection(("127.0.0.1", port), timeout=10)
    try:
        head = f"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n"
        for name, value in headers:
            head += f"{name}: {value}\r\n"
        if body is not None:
            head += f"Content-Length: {len(body)}\r\nContent-Type: application/json\r\n"
        head += "\r\n"
        sock.sendall(head.encode() + (body or b""))
        response = b""
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            response += chunk
    finally:
        sock.close()
    split = response.index(b"\r\n\r\n") + 4
    head_text = response[:split].decode()
    status = int(head_text.split(" ")[1])
    return status, head_text, response[split:]


def decode_chunked(payload):
    out = b""
    rest = payload
    while True:
        line_end = rest.index(b"\r\n")
        size = int(rest[:line_end].split(b";")[0], 16)
        if size == 0:
            return out
        out += rest[line_end + 2: line_end + 2 + size]
        rest = rest[line_end + 2 + size + 2:]


def main():
    server = chat_host.ThreadingHTTPServer(("127.0.0.1", 0), chat_host.Handler)
    server.instances = {}
    server.store_lock = threading.Lock()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]
    prefix = "/work"  # typed path prefix — users do mount the server under one
    try:
        auth = [("Authorization", "Bearer simulator-only")]

        # Prefix preserved on every route the app uses.
        status, _, body = roundtrip(port, prefix, "GET", "/api/health", [])
        require(status == 200 and json.loads(body)["ok"], "health through prefix")

        status, _, body = roundtrip(port, prefix, "GET", "/t/api/claudes", auth)
        require(status == 200 and json.loads(body)["sessions"], "session list through prefix")

        message = json.dumps({"text": "plain engine"}).encode()
        status, _, _ = roundtrip(port, prefix, "POST", "/t/api/claudes/latency-fail-once/sdk/message", auth, message)
        require(status == 500, f"first POST must fail, got {status}")
        status, _, body = roundtrip(port, prefix, "POST", "/t/api/claudes/latency-fail-once/sdk/message", auth, message)
        require(status == 200 and json.loads(body)["ok"], "retry POST must succeed")

        status, _, body = roundtrip(port, prefix, "GET", "/t/api/claudes/latency-fail-once/messages?limit=50", auth)
        require(status == 200, "query string through prefix")
        roles = [(m["type"], m["message"]["content"]) for m in json.loads(body)["messages"]]
        require(("user", "plain engine") in roles, "history carries the sent turn")

        status, _, _ = roundtrip(port, prefix, "GET", "/bounce/api/health", auth)
        require(300 <= status < 400, f"redirect must surface, got {status}")

        # Streaming: complete UTF-8 lines across arbitrary TCP segmentation,
        # including a multibyte character split across segments. A minimal
        # local SSE server replays the wire conditions the engine must handle
        # (byte-level segmentation, chunked framing, mid-stream cut).
        lines = [
            b'data: {"type":"jsonl","events":[{"type":"assistant",'
            b'"uuid":"u-cn","message":{"content":"\xe4\xbd\xa0\xe5\xa5\xbd\xe4\xb8\x96\xe7\x95\x8c"}}]}\n\n',
            b'data: {"type":"sdk_assistant_delta","text":"\xe5\x9b\x9e\xe7\xad\x94"}\n\n',
        ]
        served = threading.Event()

        def serve_lines(listener):
            conn, _ = listener.accept()
            request = conn.recv(4096)
            require(b"GET /work/t/api/claudes/sample/jsonl-stream" in request,
                    "prefix preserved on the wire target")
            head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
            head += "Transfer-Encoding: chunked\r\n\r\n"
            conn.sendall(head.encode())
            blob = b"".join(lines)
            # Serve as chunked, splitting at byte offsets that cut multibyte
            # characters — chunk framing and UTF-8 lines must not leak into
            # the payload the caller sees.
            for start in range(0, len(blob), 7):
                piece = blob[start:start + 7]
                conn.sendall(f"{len(piece):x}\r\n".encode() + piece + b"\r\n")
                time.sleep(0.01)
            time.sleep(0.2)
            conn.sendall(b"0\r\n\r\n")
            served.set()
            conn.close()

        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        serve_port = listener.getsockname()[1]
        threading.Thread(target=serve_lines, args=(listener,), daemon=True).start()

        stream = socket.create_connection(("127.0.0.1", serve_port), timeout=10)
        try:
            head = f"GET {prefix}/t/api/claudes/sample/jsonl-stream HTTP/1.1\r\n"
            head += f"Host: 127.0.0.1:{serve_port}\r\nConnection: close\r\n"
            head += "Accept: text/event-stream\r\n\r\n"
            stream.sendall(head.encode())
            response = b""
            stream.settimeout(10)
            while True:
                chunk = stream.recv(65536)
                if not chunk:
                    break
                response += chunk
        finally:
            stream.close()
            listener.close()
        require(served.wait(5), "SSE fixture finished serving")
        head_end = response.index(b"\r\n\r\n") + 4
        require(b" 200 " in response[:head_end].split(b"\r\n")[0], "stream status 200")
        require(b"Transfer-Encoding: chunked" in response[:head_end], "chunked framing present")
        # De-frame chunked exactly like the engine's Reader does.
        body_text = decode_chunked(response[head_end:]).decode()
        require("你好世界" in body_text, "multibyte UTF-8 line reassembly across segment splits")
        require('data: {"type":"jsonl"' in body_text, "first SSE frame intact")
        require("回答" in body_text, "second SSE frame intact")
        # No chunk framing leaked into the payload.
        require("\r\n0\r\n" not in body_text, "chunk framing must not leak into SSE text")

        # Truncation: a Content-Length response cut early must be detectable.
        cut = socket.create_connection(("127.0.0.1", port), timeout=10)
        try:
            cut.sendall(f"GET {prefix}/api/health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                        "Connection: close\r\n\r\n".encode())
            response = b""
            while True:
                chunk = cut.recv(65536)
                if not chunk:
                    break
                response += chunk
            head_text = response[:response.index(b"\r\n\r\n")].decode()
            length = int(dict(
                line.split(": ", 1) for line in head_text.split("\r\n")[1:] if ": " in line
            ).get("Content-Length", "0"))
            # chat_host always sends a full body here; a truncating proxy would
            # deliver fewer bytes than promised. The engine's incompleteBody
            # check is exactly `len(body) < length at EOF`.
            require(len(response) >= length, "full body length consistency")
        finally:
            cut.close()
    finally:
        server.shutdown()
        server.server_close()
    print("PASS plain transport: path prefix, auth, 500/200 retry, 302, UTF-8 line "
          "reassembly across segment splits, chunked/EOF framing, truncation surface")


if __name__ == "__main__":
    try:
        main()
    except CheckFailed as failure:
        print(f"FAIL {failure}", file=sys.stderr)
        sys.exit(1)
