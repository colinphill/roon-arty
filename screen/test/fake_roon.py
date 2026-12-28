"""A stand-in for Roon Server: discovery, registration, one or two zones and
artwork, just enough for the now-playing screen. Run it, then send commands:

    curl 'http://127.0.0.1:9330/ctl?approve'      play, pause, stop, next, seek=N,
                                                  drop, refuse, rename=NAME, group
Written from the message formats in Roon's node-roon-api and in roonapi."""
import base64, hashlib, http.server, io, json, os, socket, struct, sys, threading, time, urllib.parse
from PIL import Image, ImageDraw

CORE = "00720724-5143-4a9b-abac-0e50cba674bb"
PORT = int(os.environ.get("PORT", 9330))
TOKEN = "token-123"
TRACKS = [("First Song", "The Testers", "Album One", 200, "img-red"),
          ("二番目の曲", "試験楽団", "アルバム", 245, "img-green"),
          ("A Much Longer Title That Needs Several Lines to Be Shown in Full", "Someone & Friends", "Third", None, "img-missing")]
lock = threading.RLock()
st = {"approved": False, "state": "stopped", "track": 0, "seek": 0, "name": "Arty HDMI", "zone": None, "clients": [],
      "images": 0, "registers": []}

def zone():
    t = TRACKS[st["track"]]
    z = {"zone_id": "z1", "display_name": st["zone"] or st["name"], "state": st["state"], "is_seek_allowed": True,
         "outputs": [{"output_id": "o1", "zone_id": "z1", "display_name": st["name"]}]}
    if st["state"] != "stopped":
        z["now_playing"] = {"seek_position": st["seek"], "image_key": t[4],
                            "one_line": {"line1": t[0]}, "two_line": {"line1": t[0], "line2": t[1]},
                            "three_line": {"line1": t[0], "line2": t[1], "line3": t[2]}}
        if t[3]: z["now_playing"]["length"] = t[3]
    return z
OTHER = {"zone_id": "z2", "display_name": "Kitchen", "state": "playing",
         "outputs": [{"output_id": "o2", "zone_id": "z2", "display_name": "Kitchen"}],
         "now_playing": {"seek_position": 5, "length": 99, "three_line": {"line1": "WRONG ZONE"}}}

class Client:
    def __init__(self, sock): self.sock, self.subs, self.pending = sock, {}, None
    def frame(self, data, op=2):
        n = len(data)
        head = bytes([0x80 | op]) + (bytes([n]) if n < 126 else b"\x7e" + struct.pack(">H", n) if n < 65536 else b"\x7f" + struct.pack(">Q", n))
        with lock: self.sock.sendall(head + data)
    def moo(self, verb, name, rid, body):
        b = json.dumps(body).encode()
        self.frame(f"MOO/1 {verb} {name}\nRequest-Id: {rid}\nContent-Length: {len(b)}\nContent-Type: application/json\n\n".encode() + b)
    def registered(self):
        self.moo("CONTINUE", "Registered", self.pending, {"core_id": "core-1", "display_name": "Fake", "display_version": "2.0",
                 "token": TOKEN, "provided_services": [], "http_port": PORT})
    def zones(self, body):
        for rid in self.subs.get("zones", []): self.moo("CONTINUE", "Changed", rid, body)
    def read(self, n):
        out = b""
        while len(out) < n:
            d = self.sock.recv(n - len(out))
            if not d: raise EOFError
            out += d
        return out
    def loop(self):
        while True:
            a, b = self.read(2); n = b & 127
            if n == 126: n = struct.unpack(">H", self.read(2))[0]
            elif n == 127: n = struct.unpack(">Q", self.read(8))[0]
            mask = self.read(4); data = bytes(c ^ mask[i % 4] for i, c in enumerate(self.read(n)))
            if a & 15 == 8: return
            if a & 15 == 9: self.frame(data, 10)
            elif a & 15 in (1, 2): self.handle(data.decode())
    def handle(self, text):
        head, _, body = text.partition("\n\n")
        lines = head.split("\n"); verb, name = lines[0].split(" ")[1:3]
        rid = next(l.split(": ")[1] for l in lines if l.startswith("Request-Id"))
        body = json.loads(body) if body else {}
        if verb != "REQUEST": return
        if name.endswith("registry:1/register"):
            assert all(body.get(k) for k in ("extension_id", "display_name", "display_version", "publisher", "email")), body
            self.pending = rid; st["registers"].append(body.get("token"))
            if st["approved"] or body.get("token") == TOKEN: self.registered()
        elif name.endswith("transport:2/subscribe_zones"):
            self.subs.setdefault("zones", []).append(rid)
            self.moo("CONTINUE", "Subscribed", rid, {"zones": [OTHER, zone()]})
        elif name.endswith("transport:2/subscribe_outputs"):
            self.moo("CONTINUE", "Subscribed", rid, {"outputs": zone()["outputs"] + OTHER["outputs"]})
        else: self.moo("COMPLETE", "InvalidRequest", rid, {"message": name})

def push(body):
    for c in list(st["clients"]):
        try: c.zones(body)
        except OSError: pass

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_GET(self):
        path, _, q = self.path.partition("?")
        if path == "/api" and "Upgrade" in self.headers:
            key = base64.b64encode(hashlib.sha1((self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
            self.wfile.write(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {key}\r\n\r\n".encode())
            c = Client(self.connection); st["clients"].append(c)
            try: c.loop()
            except (EOFError, OSError): pass
            st["clients"].remove(c); self.close_connection = True
        elif path.startswith("/api/image/"):
            st["images"] += 1
            col = {"img-red": (220, 30, 30), "img-green": (30, 200, 60)}.get(path.rsplit("/", 1)[1])
            if not col: return self.reply(404, b"no such image")
            w = int(urllib.parse.parse_qs(q)["width"][0])
            im = Image.new("RGB", (w, w), col); ImageDraw.Draw(im).rectangle((w // 4, w // 4, w // 2, w // 2), fill=(250, 250, 250))
            b = io.BytesIO(); im.save(b, "JPEG", quality=95); self.reply(200, b.getvalue(), "image/jpeg")
        elif path == "/ctl": self.reply(200, json.dumps(self.ctl(urllib.parse.unquote(q))).encode())
        else: self.reply(404, b"")
    def reply(self, code, body, ctype="text/plain"):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.send_header("Content-Type", ctype); self.end_headers(); self.wfile.write(body)
    def ctl(self, cmd):
        cmd, _, arg = cmd.partition("=")
        if cmd == "approve":
            st["approved"] = True
            for c in st["clients"]: c.registered()
        elif cmd == "refuse": st["approved"] = False
        elif cmd in ("play", "pause", "stop"):
            st["state"] = {"play": "playing", "pause": "paused", "stop": "stopped"}[cmd]
            push({"zones_changed": [zone()]})
        elif cmd == "next":
            st["track"] = (st["track"] + 1) % len(TRACKS); st["seek"] = 0; push({"zones_changed": [zone()]})
        elif cmd == "seek":
            st["seek"] = int(arg); push({"zones_seek_changed": [{"zone_id": "z1", "seek_position": st["seek"], "queue_time_remaining": 0}]})
        elif cmd == "group": st["zone"] = arg or None; push({"zones_changed": [zone()]})
        elif cmd == "rename": st["name"] = arg; push({"zones_changed": [zone()]})
        elif cmd == "drop":
            for c in list(st["clients"]): c.sock.shutdown(socket.SHUT_RDWR)
        return {k: st[k] for k in ("approved", "state", "track", "images", "registers")} | {"clients": len(st["clients"])}

def sood():
    prop = lambda k, v: bytes([len(k)]) + k.encode() + struct.pack(">H", len(v)) + v.encode()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("", 9003))
    try: s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton("239.255.90.90") + socket.inet_aton("0.0.0.0"))
    except OSError: pass
    while True:
        d, a = s.recvfrom(2048)
        if d[:6] != b"SOOD\x02Q": continue
        # First what a Roon Bridge might say, and rubbish: both must be ignored
        s.sendto(b"SOOD\x02R" + prop("service_id", "5e2042ad-9bc5-4508-be92-ff68f19bdc93") + prop("unique_id", "bridge") + prop("http_port", "9"), a)
        s.sendto(b"SOOD\x02R\xff\xff\xffrubbish", a)
        s.sendto(b"SOOD\x02R" + prop("name", "Fake") + prop("service_id", CORE) + prop("unique_id", "core-1") + prop("http_port", str(PORT)), a)

def ticker():
    while True:
        time.sleep(1)
        if st["state"] == "playing":
            st["seek"] += 1; push({"zones_seek_changed": [{"zone_id": "z1", "seek_position": st["seek"], "queue_time_remaining": 0}]})

if __name__ == "__main__":
    threading.Thread(target=sood, daemon=True).start()
    if "--no-tick" not in sys.argv: threading.Thread(target=ticker, daemon=True).start()
    http.server.ThreadingHTTPServer.daemon_threads = True
    srv = http.server.ThreadingHTTPServer(("", PORT), Handler)
    print("fake roon ready", flush=True)
    srv.serve_forever()
