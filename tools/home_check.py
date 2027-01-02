"""Plays Home Assistant for tools/home_check.m: signs in with the token "a-token-for-checks-only" and answers any command with
what was asked and a long list. Nothing but Python is needed: python3 tools/home_check.py 8199"""
import base64, hashlib, json, socketserver, struct, sys


class Talk(socketserver.StreamRequestHandler):
    def say(self, x):
        raw = json.dumps(x).encode()
        n = len(raw)
        head = bytes([0x81]) + (bytes([n]) if n < 126 else b"\x7e" + struct.pack(">H", n) if n < 65536 else b"\x7f" + struct.pack(">Q", n))
        self.wfile.write(head + raw)

    def hear(self):
        while True:
            a, b = self.rfile.read(2)
            n = b & 127
            if n > 125:
                n = struct.unpack(">H", self.rfile.read(2))[0] if n == 126 else struct.unpack(">Q", self.rfile.read(8))[0]
            mask, raw = self.rfile.read(4), self.rfile.read(n)
            if a & 15 == 8:
                return None
            if a & 15 == 1:
                return json.loads(bytes(c ^ mask[i % 4] for i, c in enumerate(raw)))

    def handle(self):
        path, key = self.rfile.readline().split()[1], b""
        while (line := self.rfile.readline().strip()):
            if line.lower().startswith(b"sec-websocket-key:"):
                key = line.split(b":", 1)[1].strip()
        if path != b"/under/api/websocket" or not key:
            self.wfile.write(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n")
            return
        yes = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        self.wfile.write(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + yes + b"\r\n\r\n")
        self.say({"type": "auth_required", "ha_version": "0"})
        if (self.hear() or {}).get("access_token") != "a-token-for-checks-only":
            self.say({"type": "auth_invalid", "message": "no"})
            return
        self.say({"type": "auth_ok", "ha_version": "0"})
        asked = self.hear()
        # the line that stays open: two messages on their own, then an answer to each question, then the end
        if asked and asked["type"] == "kayato/subscribe":
            self.say({"id": asked["id"], "type": "result", "success": True, "result": None})
            for at in (1, 2):
                self.say({"id": asked["id"], "type": "event", "event": {"phase": "play", "at": at}})
            while (asked := self.hear()) and asked["type"] == "ping":
                self.say({"id": asked["id"], "type": "pong"})
            return
        if asked and asked["type"] != "silence":
            self.say({"id": 99, "type": "event"})
            self.say({"id": asked["id"], "type": "result", "success": True, "result": {"asked": asked, "long": "x" * 3_000_000}})
        self.hear()


socketserver.ThreadingTCPServer.allow_reuse_address = True
with socketserver.ThreadingTCPServer(("127.0.0.1", int(sys.argv[1])), Talk) as s:
    s.daemon_threads = True
    s.serve_forever()
