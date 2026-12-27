"""Wire test of the actual native local Executor transport. Fake frames only.

The fixture does not start subprocesses based on requests or execute shell text.
Only the separately compiled Swift protocol test executable is started here.
"""
import base64
import hashlib
import json
import socket
import struct
import subprocess
import sys
import threading


def exact(conn, n):
    data = b''
    while len(data) < n:
        part = conn.recv(n-len(data))
        assert part, 'incomplete frame'
        data += part
    return data


def outgoing(conn, opcode, data, fin=True):
    assert len(data) < 126
    conn.sendall(bytes([(128 if fin else 0) | opcode, len(data)]) + data)


def incoming(conn):
    a, b = exact(conn, 2)
    assert b & 128 and a & 128
    n = b & 127
    if n == 126: n = struct.unpack('!H', exact(conn, 2))[0]
    if n == 127: n = struct.unpack('!Q', exact(conn, 8))[0]
    assert n < 512*1024
    mask = exact(conn, 4)
    data = exact(conn, n)
    return a & 15, bytes(v ^ mask[i % 4] for i, v in enumerate(data))


def test(exe, mode):
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0)); listener.listen(1)
    listener.settimeout(30)
    errors = []

    def serve():
        try:
            conn, _ = listener.accept()
            with conn:
                conn.settimeout(20)
                if mode == 'http-proxy':
                    connect = b''
                    while not connect.endswith(b'\r\n\r\n'):
                        connect += exact(conn, 1)
                        assert len(connect) < 16384
                    assert connect.startswith(b'CONNECT unresolvable.invalid:7729 HTTP/1.1\r\n')
                    conn.sendall(b'HTTP/1.1 200 Connection Established\r\n\r\n')
                if mode == 'socks5':
                    assert exact(conn, 3) == bytes([5, 1, 0])
                    conn.sendall(bytes([5, 0]))
                    assert exact(conn, 4) == bytes([5, 1, 0, 3])
                    n = exact(conn, 1)[0]
                    assert exact(conn, n) == b'unresolvable.invalid'
                    assert struct.unpack('!H', exact(conn, 2))[0] == 7729
                    conn.sendall(bytes([5, 0, 0, 1, 127, 0, 0, 1, 30, 49]))
                request = b''
                while not request.endswith(b'\r\n\r\n'):
                    request += exact(conn, 1)
                    assert len(request) < 16384
                lines = request.decode().split('\r\n')
                assert lines[0] == 'GET /fixture/api/local/exec/ws?token=synthetic-tab HTTP/1.1'
                headers = dict((k.lower(), v.strip()) for k, v in (line.split(':', 1) for line in lines[1:] if line))
                assert headers['authorization'] == 'Bearer synthetic-panel'
                assert headers['upgrade'] == 'websocket'
                assert headers['sec-websocket-version'] == '13'
                assert len(base64.b64decode(headers['sec-websocket-key'])) == 16
                if mode == 'redirect':
                    conn.sendall(b'HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:9/unsafe\r\nContent-Length: 0\r\n\r\n')
                    return
                accept = base64.b64encode(hashlib.sha1((headers['sec-websocket-key']+'258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest()).decode()
                if mode == 'bad-accept': accept = 'incorrect'
                conn.sendall(('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: '+accept+'\r\n\r\n').encode())
                if mode == 'bad-accept':
                    assert not conn.recv(1)
                    return
                outgoing(conn, 1, b'{"type":"ready"}')
                op, data = incoming(conn)
                assert op == 1 and json.loads(data) == {'type':'exec','cmd':'SYNTHETIC-NOT-EXECUTED','timeout':10}
                content = '{"type":"stdout","data":"你好🌨"}'.encode()
                cut = content.index('你'.encode())+1
                outgoing(conn, 1, content[:cut], False)
                outgoing(conn, 9, b'ping')
                assert incoming(conn) == (10, b'ping')
                outgoing(conn, 0, content[cut:])
                outgoing(conn, 1, b'{"type":"exit","code":0,"status":"done"}')
        except BaseException as e:
            errors.append(e)
        finally:
            listener.close()

    thread = threading.Thread(target=serve, daemon=True); thread.start()
    subprocess.run([exe, str(listener.getsockname()[1]), mode], check=True, timeout=40)
    thread.join(40)
    assert not thread.is_alive() and not errors, errors


if __name__ == '__main__':
    for mode in ('valid', 'http-proxy', 'socks5', 'bad-accept', 'redirect'):
        test(sys.argv[1], mode)
