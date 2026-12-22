"""The other end of the probe's or the driver's WebSocket, for the player-sample scripts."""
import base64
import hashlib
import json
import socket
import struct
import threading
import time


class Listener:
    """A WebSocket server with just what the probe and the driver need: text messages, one client at a time."""

    def __init__(self):
        self.messages = []  # (connection number, message) in the order they came
        self.raw = []
        self.conn = None
        self.conns = 0
        self.hold = 0
        self.server = socket.create_server(("127.0.0.1", 0))
        self.port = self.server.getsockname()[1]
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            conn, _ = self.server.accept()
            threading.Thread(target=self.serve, args=(conn,), daemon=True).start()

    def serve(self, conn):
        try:
            f = conn.makefile("rb")
            key = None
            while True:
                line = f.readline().strip()
                if not line:
                    break
                if line.lower().startswith(b"sec-websocket-key:"):
                    key = line.split(b":", 1)[1].strip()
            if key is None:
                return
            time.sleep(self.hold)
            accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
            conn.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                         b"Sec-WebSocket-Accept: " + accept + b"\r\n\r\n")
            self.conns += 1
            number = self.conns
            self.conn = conn
            text = b""
            while True:
                head = f.read(2)
                if len(head) < 2:
                    return
                size = head[1] & 127
                if size > 125:
                    size = struct.unpack(">H" if size == 126 else ">Q", f.read(2 if size == 126 else 8))[0]
                mask = f.read(4)
                data = f.read(size)
                data = bytes(a ^ b for a, b in zip(data, mask * (size // 4 + 1)))
                if head[0] & 15 in (0, 1):
                    text += data
                    if head[0] & 128:
                        self.raw.append(text.decode())
                        self.messages.append((number, json.loads(text)))
                        text = b""
        except OSError:
            pass
        finally:
            conn.close()

    def send(self, message):
        text = json.dumps(message).encode()
        size = bytes([len(text)]) if len(text) < 126 else b"\x7e" + struct.pack(">H", len(text))
        self.conn.sendall(b"\x81" + size + text)

    def drop(self):
        self.conn.shutdown(socket.SHUT_RDWR)
