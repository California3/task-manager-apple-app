"""Local-only fake CONNECT and SOCKS5 proxy used to verify transport routing.
No arbitrary forwarding; serves only the synthetic test.invalid target.
"""
import base64
import socket
import select
import socketserver
import ssl
import struct
import sys
import threading

def read_exact(f, n):
    v = f.read(n)
    if len(v) != n:
        raise EOFError
    return v

class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        if self.server.mode == "http":
            first = self.rfile.readline(4096)
            headers = {}
            while True:
                line = self.rfile.readline(4096)
                if line in (b"\r\n", b""):
                    break
                k, v = line.split(b":", 1)
                headers[k.lower()] = v.strip()
            suffix = (b"443" if self.server.tls else b"80") + b" HTTP/1.1\r\n"
            expected = [b"CONNECT " + host + b":" + suffix for host in ([b"test.invalid", b"wrong.invalid"] if self.server.tls else [b"test.invalid"])]
            if first not in expected:
                raise ValueError(first)
            if self.server.auth and headers.get(b"proxy-authorization") != b"Basic " + base64.b64encode(b"proxy-user:proxy-pass"):
                self.wfile.write(b'HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="fixture"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                self.wfile.flush()
                return
            self.wfile.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        else:
            ver, count = read_exact(self.rfile, 2)
            methods = read_exact(self.rfile, count)
            required = 2 if self.server.auth else 0
            if ver != 5 or required not in methods:
                raise ValueError("bad SOCKS greeting")
            self.wfile.write(bytes((5, required)))
            self.wfile.flush()
            if self.server.auth:
                version, count = read_exact(self.rfile, 2)
                username = read_exact(self.rfile, count)
                password = read_exact(self.rfile, read_exact(self.rfile, 1)[0])
                if (version, username, password) != (1, b"proxy-user", b"proxy-pass"):
                    self.wfile.write(b"\x01\x01")
                    self.wfile.flush()
                    return
                self.wfile.write(b"\x01\x00")
                self.wfile.flush()
            ver, cmd, reserved, addr = read_exact(self.rfile, 4)
            if (ver, cmd, reserved, addr) != (5, 1, 0, 3):
                raise ValueError("expected domain CONNECT")
            host = read_exact(self.rfile, read_exact(self.rfile, 1)[0])
            port = struct.unpack("!H", read_exact(self.rfile, 2))[0]
            if host not in ([b"test.invalid", b"wrong.invalid"] if self.server.tls else [b"test.invalid"]) or port != (443 if self.server.tls else 80):
                raise ValueError((host, port))
            self.wfile.write(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x50")
        self.wfile.flush()
        if self.server.workspace_port:
            # Fixed local fixture only; never forward to the requested host.
            with socket.create_connection(("127.0.0.1", self.server.workspace_port), timeout=3) as origin:
                peers = {self.connection: origin, origin: self.connection}
                while peers:
                    readable, _, _ = select.select(list(peers), [], [], 45)
                    if not readable:
                        break
                    for source in readable:
                        data = source.recv(65536)
                        if not data:
                            return
                        peers[source].sendall(data)
            return
        if self.server.tls:
            try:
                tls = self.server.tls.wrap_socket(self.connection, server_side=True)
            except ssl.SSLError:
                print(self.server.mode, "TLS rejected", flush=True)
                return
            self.rfile = tls.makefile("rb")
            self.wfile = tls.makefile("wb")
        request = self.rfile.readline(4096)
        headers = {}
        while True:
            line = self.rfile.readline(4096)
            if line in (b"\r\n", b""):
                break
            k, v = line.split(b":", 1)
            headers[k.lower()] = v.strip()
        if b"proxy-authorization" in headers:
            raise ValueError("proxy credentials leaked into origin request")
        path = request.split(b" ")[1]
        if path.startswith(b"/plugins/artifacts/") and self.server.artifact:
            if headers.get(b"authorization") is not None:
                raise ValueError("credential injected into artifact")
            if path.startswith(b"/plugins/artifacts/api/data"):
                content, mime, code = b'{"marker":"route-ok"}', b"application/json", b"200 OK"
            elif path.startswith(b"/plugins/artifacts/frame"):
                content, mime, code = b'<html><body>frame-route-ok</body></html>', b"text/html", b"200 OK"
            elif path.startswith(b"/plugins/artifacts/asset.js"):
                content, mime, code = b'document.body.dataset.asset="asset-ok";', b"application/javascript", b"200 OK"
            else:
                content = ("""<!doctype html><html><body><iframe src="frame"></iframe><script src="asset.js"></script>
<script>fetch('api/data').then(r=>r.json()).then(v=>document.body.dataset.api=v.marker).catch(e=>document.body.dataset.api='error:'+e);
fetch('http://127.0.0.1:""" + str(self.server.canary) + """/CANARY').then(()=>document.body.dataset.external='leaked').catch(()=>document.body.dataset.external='blocked');
</script></body></html>""").encode()
                mime, code = b"text/html", b"200 OK"
        elif headers.get(b"authorization") != b"Bearer local-test-token":
            raise ValueError("wrong API credential")
        elif path == b"/stream":
            content, mime, code = b"data: hello\n\n", b"text/event-stream", b"200 OK"
        elif path == b"/file":
            content, mime, code = b"abc", b"application/octet-stream", b"206 Partial Content"
        elif path == b"/api":
            content, mime, code = b'{"ok":true}', b"application/json", b"200 OK"
        elif path.endswith(b"/api/health"):
            content, mime, code = b'{"ok":true,"knownStatuses":[]}', b"application/json", b"200 OK"
        else:
            content, mime, code = b'[]', b"application/json", b"200 OK"
        self.wfile.write(b"HTTP/1.1 " + code + b"\r\nContent-Type: " + mime +
                         b"\r\nContent-Length: " + str(len(content)).encode() +
                         b"\r\nConnection: close\r\n\r\n" + content)
        self.wfile.flush()
        print(self.server.mode, path.decode(), flush=True)

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

if __name__ == "__main__":
    servers = []
    context = None
    if "--tls" in sys.argv:
        index = sys.argv.index("--tls")
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(sys.argv[index+1], sys.argv[index+2])
    for mode in ("http", "socks5"):
        server = Server(("127.0.0.1", 0), Handler)
        server.mode = mode
        server.auth = "--auth" in sys.argv
        server.tls = context
        server.workspace_port = int(sys.argv[sys.argv.index("--workspace-port") + 1]) if "--workspace-port" in sys.argv else 0
        server.artifact = "--artifact" in sys.argv
        server.canary = int(sys.argv[sys.argv.index("--artifact") + 1]) if server.artifact else 0
        servers.append(server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
    print(*(server.server_address[1] for server in servers), flush=True)
    threading.Event().wait()
