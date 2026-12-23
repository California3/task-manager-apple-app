#!/usr/bin/env python3
"""Test-only loopback proxy: no outbound destinations other than the fixture.
The fake .local host cannot resolve via the device's default network, so a
successful browser load proves that WebKit used the chosen app proxy.
"""
import argparse
import select
import socket
import socketserver
from urllib.parse import urlsplit

HOST = "tm-browser-fixture.local"

def read_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data

class Proxy(socketserver.BaseRequestHandler):
    def handle(self):
        client = self.request
        client.settimeout(20)
        port = self.server.target_port
        upstream = None
        try:
            first = read_exact(client, 1)
            if first == b"\x05":
                offered = read_exact(client, read_exact(client, 1)[0])
                if 0 not in offered:
                    client.sendall(b"\x05\xff")
                    return
                client.sendall(b"\x05\x00")
                version, command, _, kind = read_exact(client, 4)
                if version != 5 or command != 1 or kind != 3:
                    return
                host = read_exact(client, read_exact(client, 1)[0]).decode("ascii").lower()
                dst = int.from_bytes(read_exact(client, 2), "big")
                if (host, dst) != (HOST, port):
                    return
                upstream = socket.create_connection(("127.0.0.1", port), timeout=10)
                client.sendall(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00")
                print("SOCKS5 fixture tunnel", flush=True)
            else:
                header = first
                while b"\r\n\r\n" not in header:
                    if len(header) > 65536:
                        return
                    header += read_exact(client, 1)
                line, rest = header.split(b"\r\n", 1)
                method, address, protocol = line.decode("ascii").split(" ", 2)
                if method == "CONNECT":
                    if address.lower() != f"{HOST}:{port}":
                        return
                    upstream = socket.create_connection(("127.0.0.1", port), timeout=10)
                    client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                    print("HTTP CONNECT fixture tunnel", flush=True)
                else:
                    u = urlsplit(address)
                    if u.scheme != "http" or (u.hostname, u.port) != (HOST, port):
                        return
                    upstream = socket.create_connection(("127.0.0.1", port), timeout=10)
                    path = u.path or "/"
                    if u.query:
                        path += "?" + u.query
                    headers = [line for line in rest.split(b"\r\n") if not line.lower().startswith((b"proxy-authorization:", b"proxy-connection:"))]
                    upstream.sendall(f"{method} {path} {protocol}\r\n".encode() + b"\r\n".join(headers))
                    print("HTTP forwarding fixture request", flush=True)
            client.settimeout(None)
            upstream.settimeout(None)
            while True:
                ready, _, _ = select.select([client, upstream], [], [], 60)
                if not ready:
                    return
                for source in ready:
                    chunk = source.recv(65536)
                    if not chunk:
                        return
                    (upstream if source is client else client).sendall(chunk)
        except (OSError, ValueError, EOFError):
            return
        finally:
            if upstream:
                upstream.close()

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", required=True, type=int)
    parser.add_argument("--target-port", required=True, type=int)
    args = parser.parse_args()
    with Server(("127.0.0.1", args.port), Proxy) as server:
        server.target_port = args.target_port
        server.serve_forever()
