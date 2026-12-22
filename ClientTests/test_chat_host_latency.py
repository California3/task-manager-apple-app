"""Self-check for the chat_host latency fixtures (no Swift toolchain needed).

Verifies the synthetic protocol contract the client acceptance tests rely on:
- latency-echo: delayed canonical user echo (>= 0.5 s after the POST), slow
  assistant deltas that concatenate to exactly the formal reply text, then
  sdk_turn_done; history carries both turns.
- latency-fail-once / latency-fail-always: message POST failure surface.
- latency-drop: partial delta then the SSE feed is cut, while history already
  holds the full turn so a reconnecting client can catch up.
- /bounce/*: 302 with a Location header (redirects must not be followed).
- "Live channel ready" uses a stable uuid so reconnects do not stack rows.

Run: python3 ClientTests/test_chat_host_latency.py
"""
import http.client
import json
import os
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


def start_server():
    server = chat_host.ThreadingHTTPServer(("127.0.0.1", 0), chat_host.Handler)
    server.instances = {}
    server.store_lock = threading.Lock()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, server.server_address[1]


def request(port, method, path, body=None, token=None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    headers = {}
    payload = None
    if body is not None:
        payload = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = "Bearer " + token
    conn.request(method, path, body=payload, headers=headers)
    response = conn.getresponse()
    data = response.read()
    conn.close()
    return response.status, response.getheaders(), data


def post_message(port, instance, sid, text):
    status, _, data = request(port, "POST", f"{instance}/api/claudes/{sid}/sdk/message",
                              {"text": text}, token="simulator-only")
    return status, data


def fetch_messages(port, instance, sid):
    status, _, data = request(port, "GET", f"{instance}/api/claudes/{sid}/messages")
    require(status == 200, f"messages http {status}")
    return json.loads(data)


def open_stream(port, path, sink):
    """Append SSE frames (and a final {"type": "_closed"}) to sink."""
    def run():
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
        try:
            conn.request("GET", path)
            response = conn.getresponse()
            require(response.status == 200, f"stream http {response.status}")
            ctype = response.getheader("Content-Type")
            require(ctype == "text/event-stream", f"stream content-type {ctype}")
            while True:
                line = response.readline()
                if not line:
                    sink.append({"type": "_closed"})
                    return
                text = line.decode().strip()
                if text.startswith("data: "):
                    sink.append(json.loads(text[6:]))
        except (OSError, http.client.HTTPException):
            sink.append({"type": "_closed"})
        finally:
            conn.close()

    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return thread


def wait_for(predicate, sink, timeout, label):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate(sink):
            return time.monotonic()
        time.sleep(0.05)
    raise CheckFailed(label + f" (frames so far: {sink!r})")


def check_echo(port):
    sink = []
    open_stream(port, "/echo/api/claudes/latency-echo/jsonl-stream", sink)
    time.sleep(0.2)
    sent = time.monotonic()
    status, _ = post_message(port, "/echo", "latency-echo", "hello latency")
    require(status == 200, f"echo POST http {status}")

    def has_user(frames):
        return any(f.get("type") == "jsonl" and any(e.get("type") == "user" for e in f.get("events", []))
                   for f in frames)

    wait_for(has_user, sink, 10, "delayed user echo never arrived")
    echo_lag = time.monotonic() - sent
    require(echo_lag >= 0.5, f"user echo was not delayed (lag {echo_lag:.2f}s)")

    def done(frames):
        return any(f.get("type") == "sdk_turn_done" for f in frames)

    wait_for(done, sink, 15, "sdk_turn_done never arrived")
    deltas = "".join(f.get("text") or "" for f in sink if f.get("type") == "sdk_assistant_delta")
    assistants = [e for f in sink if f.get("type") == "jsonl" for e in f.get("events", [])
                  if e.get("type") == "assistant" and e.get("message", {}).get("content") != "Live channel ready"]
    require(len(assistants) == 1, f"expected one assistant reply event, got {assistants!r}")
    final = assistants[0]["message"]["content"]
    require(final == "Received hello latency", f"assistant text {final!r}")
    require(deltas == final, f"deltas {deltas!r} != final {final!r}")

    reply_index = next(i for i, f in enumerate(sink)
                       if f.get("type") == "jsonl"
                       and any(e.get("message", {}).get("content") == "Received hello latency"
                               for e in f.get("events", [])))
    done_index = next(i for i, f in enumerate(sink) if f.get("type") == "sdk_turn_done")
    require(done_index > reply_index, "turn_done must follow the final jsonl")
    busy = [f for f in sink if f.get("type") == "sdk_busy"]
    require(any(f.get("busy") for f in busy) and any(not f.get("busy") for f in busy), "busy True/False pair")

    history = fetch_messages(port, "/echo", "latency-echo")
    roles = [(m.get("type"), m.get("message", {}).get("content")) for m in history["messages"]]
    require(("user", "hello latency") in roles, f"user turn missing from history {roles!r}")
    require(("assistant", "Received hello latency") in roles, f"assistant turn missing from history {roles!r}")
    print("PASS latency-echo: delayed user echo, delta concatenation, turn_done, busy pair, history")


def check_fail(port):
    status, _ = post_message(port, "/fail", "latency-fail-once", "first")
    require(status == 500, f"fail-once first http {status}")
    status, _ = post_message(port, "/fail", "latency-fail-once", "second")
    require(status == 200, f"fail-once retry http {status}")
    for text in ("a", "b"):
        status, _ = post_message(port, "/fail", "latency-fail-always", text)
        require(status == 500, f"fail-always http {status}")
    print("PASS latency-fail-once / latency-fail-always: message POST failure surface")


def check_drop(port):
    sink = []
    open_stream(port, "/drop/api/claudes/latency-drop/jsonl-stream", sink)
    time.sleep(0.2)
    sent = time.monotonic()
    status, _ = post_message(port, "/drop", "latency-drop", "cut the feed")
    require(status == 200, f"drop POST http {status}")

    def cut(frames):
        return any(f.get("type") == "_closed" for f in frames)

    wait_for(cut, sink, 10, "stream was never cut")
    deltas = "".join(f.get("text") or "" for f in sink if f.get("type") == "sdk_assistant_delta")
    require(deltas == "Received", f"partial delta {deltas!r}")
    history = fetch_messages(port, "/drop", "latency-drop")
    roles = [(m.get("type"), m.get("message", {}).get("content")) for m in history["messages"]]
    require(("assistant", "Received cut the feed") in roles, f"catch-up source missing {roles!r}")

    # While the cut persists, a reconnecting subscriber is cut again without
    # any frames: the reconnecting notice must stay observable and the turn
    # must only be recoverable from history (no sdk_turn_done ever fires).
    second = []
    open_stream(port, "/drop/api/claudes/latency-drop/jsonl-stream", second)
    sent_done = wait_for(lambda frames: any(f.get("type") == "_closed" for f in frames),
                         second, 10, "reconnecting subscriber was never cut")
    require(not any(f.get("type") == "sdk_turn_done" for f in second),
            "the cut feed must not emit sdk_turn_done")
    require(sent_done - sent <= 5.5, f"cut window too long ({sent_done - sent:.2f}s)")

    # After the cut window closes, a fresh subscriber gets the stable ready uuid.
    time.sleep(max(0.0, sent + 5.2 - time.monotonic()))
    third = []
    open_stream(port, "/drop/api/claudes/latency-drop/jsonl-stream", third)

    def ready(frames):
        return any(e.get("uuid") == "live-channel-ready"
                   for f in frames if f.get("type") == "jsonl" for e in f.get("events", []))

    wait_for(ready, third, 10, "post-cut feed never opened")
    print("PASS latency-drop: partial delta, 5s cut window, history catch-up, no turn_done")


def check_bounce(port):
    status, headers, _ = request(port, "GET", "/bounce/api/health")
    require(status == 302, f"bounce http {status}")
    location = dict((k.lower(), v) for k, v in headers).get("location", "")
    require(location.startswith("https://"), f"bounce location {location!r}")
    print("PASS /bounce: 302 redirect surface for the no-follow client path")


def check_stable_ready(port):
    first, second = [], []
    open_stream(port, "/stable/api/claudes/sample/jsonl-stream", first)
    open_stream(port, "/stable/api/claudes/sample/jsonl-stream", second)

    def both_ready(a, b):
        def one(frames):
            return [e.get("uuid") for f in frames if f.get("type") == "jsonl" for e in f.get("events", [])
                    if e.get("message", {}).get("content") == "Live channel ready"]
        return one(a) and one(b)

    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if both_ready(first, second):
            break
        time.sleep(0.05)
    else:
        raise CheckFailed("stable ready uuid: feeds never opened")

    def ready_uuid(frames):
        for f in frames:
            if f.get("type") != "jsonl":
                continue
            for e in f.get("events", []):
                if e.get("message", {}).get("content") == "Live channel ready":
                    return e.get("uuid")
        return None

    require(ready_uuid(first) == ready_uuid(second) == "live-channel-ready",
            f"ready uuids {ready_uuid(first)!r} / {ready_uuid(second)!r}")
    print("PASS stable 'Live channel ready' uuid across reconnects")


def main():
    server, port = start_server()
    try:
        check_echo(port)
        check_fail(port)
        check_drop(port)
        check_bounce(port)
        check_stable_ready(port)
    finally:
        server.shutdown()
        server.server_close()
    print("PASS all chat_host latency fixture checks")


if __name__ == "__main__":
    try:
        main()
    except CheckFailed as failure:
        print(f"FAIL {failure}", file=sys.stderr)
        sys.exit(1)
