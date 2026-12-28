"""Now-playing screen: follows one Roon zone and draws it on /dev/fb0."""
import fcntl
import json
import logging
import mmap
import os
import signal
import socket
import struct
import sys
import threading
import time
import urllib.request

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "lib")]        # python3 -I leaves these out
from roonapi import RoonApi                             # noqa: E402
from roonapi.soodmessage import SOODMessage             # noqa: E402

import render                                           # noqa: E402
from render import H, SHIFT, W, Now, Picture            # noqa: E402

log = logging.getLogger("screen")
CONF = os.environ.get("SCREEN_CONF", "/boot/screen.conf")
STATE = os.path.join(os.environ.get("STATE_DIRECTORY", "/var/lib/roon-screen"), "tokens.json")
SIGNAL = os.environ.get("SCREEN_SIGNAL", "/proc/asound/ArtyHDMI/pcm0p/sub0/hw_params")
BLACK_STOPPED = float(os.environ.get("SCREEN_BLACK_AFTER", 5 * 60))   # seconds
BLACK_STILL = 6 * BLACK_STOPPED                         # paused, or showing a notice
SHIFT_EVERY = 10 * 60
APP = {"extension_id": "roon-arty.now-playing", "display_name": "Arty Now Playing",
       "display_version": "1.0", "publisher": "roon-arty", "email": "none@example.com"}
CORE_SERVICE = "00720724-5143-4a9b-abac-0e50cba674bb"


# ---- Settings and saved approvals ------------------------------------------
def read_conf(path=None):
    conf = {"zone": "Arty HDMI", "server": "", "screen": "on"}
    try:
        with open(path or CONF, encoding="utf-8-sig", errors="replace") as f:
            for line in f:
                key, eq, value = line.partition("=")
                if eq and key.strip().lower() in conf and not line.lstrip().startswith("#"):
                    conf[key.strip().lower()] = value.strip().strip("\"'")
    except OSError as e:
        log.warning("no settings file (%s), using defaults", e)
    conf["zone"] = conf["zone"] or "Arty HDMI"
    return conf


def load_tokens():
    try:
        with open(STATE) as f:
            return dict(json.load(f))
    except (OSError, ValueError, TypeError):
        return {}


def save_token(core_id, token):
    tokens = load_tokens()
    if tokens.get(core_id) == token:
        return
    tokens[core_id] = token
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE + ".new", "w") as f:
        json.dump(tokens, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(STATE + ".new", STATE)


# ---- Roon ------------------------------------------------------------------
def discover(server="", wait=3.0, known=()):
    """Returns (host, port, core_id) or None. Only a Roon Server will do: other
    Roon software, such as the Roon Bridge on this board, may answer as well."""
    def prop(k, v):
        return bytes([len(k)]) + k.encode() + struct.pack(">H", len(v)) + v.encode()
    query = b"SOOD\x02Q" + prop("query_service_id", CORE_SERVICE) + prop("_tid", os.urandom(8).hex())
    host, _, port = server.partition(":")
    found = None
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 4)
        for dest in ([host] if host else ["239.255.90.90", "255.255.255.255"]):
            try:
                s.sendto(query, (dest, 9003))
            except OSError as e:
                log.debug("query to %s: %s", dest, e)
        end = time.monotonic() + wait
        while (left := end - time.monotonic()) > 0:
            s.settimeout(left)
            try:
                data, addr = s.recvfrom(4096)
                p = SOODMessage(data).as_dictionary["properties"]
            except socket.timeout:
                break
            except Exception as e:                      # not a message we understand
                log.debug("ignored reply: %r", e)
                continue
            if p.get("service_id") != CORE_SERVICE or not p.get("unique_id") or not p.get("http_port"):
                continue
            found = (addr[0], int(p["http_port"]), p["unique_id"])
            if host or not known or p["unique_id"] in known:
                break                                   # else look for one that knows us
    if host and port:
        return host, int(port), found[2] if found else host
    if host and not found:
        return host, 9330, host
    return found


class Api(RoonApi):
    """roonapi with the parts replaced that hold on to out-of-date state."""

    def __init__(self, token, host, port, changed):
        self._zones, self._outputs, self._state_callbacks, self._exit = {}, {}, [], False
        self._core_id = self._core_name = None
        self._changed = changed
        super().__init__(APP, token, host, port, blocking_init=False)

    def _get_zones(self):                               # the subscription fills these
        return self._zones

    def _get_outputs(self):
        return self._outputs

    def _socket_watcher(self):                          # the main loop reconnects
        pass

    def _socket_connected(self):
        try:                                            # notice a server that vanished
            self._roonsocket._socket.sock.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_USER_TIMEOUT, 30000)
        except (AttributeError, OSError):
            pass
        super()._socket_connected()

    def _on_state_change(self, msg):
        if isinstance(msg, dict):
            if "zones" in msg:
                self._zones.clear()
            for key in ("zones", "zones_added", "zones_changed"):
                for zone in msg.get(key) or []:         # an absent field means gone
                    zone.setdefault("now_playing", None)
                    zone["seek_position"] = (zone["now_playing"] or {}).get("seek_position")
            super()._on_state_change(msg)
        self._changed.set()

    @property
    def lost(self):
        return self._roonsocket.failed_state

    @property
    def connected(self):
        return self._roonsocket.connected

    def find_zone(self, name):
        """The zone with this name, or the one this output is grouped into."""
        same = lambda z: (z.get("display_name") or "").strip().casefold() == name.strip().casefold()
        zones = [dict(z) for z in list(self._zones.values())]
        for z in zones:
            if any(same(o) for o in z.get("outputs") or []):
                return z
        return next((z for z in zones if same(z)), None)

    def zone_names(self):
        return sorted(z["display_name"] for z in list(self._zones.values()) if z.get("display_name"))


# ---- What the board is sending ---------------------------------------------
def read_signal():
    """Format on the HDMI cable, from the audio driver. None when closed."""
    try:
        with open(SIGNAL) as f:
            p = dict(l.strip().split(": ", 1) for l in f if ": " in l)
        ch, rate = int(p["channels"]), int(p["rate"].split()[0])
    except (OSError, KeyError, ValueError):
        return None
    layout = {2: "stereo", 6: "5.1", 8: "7.1"}.get(ch, f"{ch} ch")
    if p.get("format", "").startswith("DSD"):
        return f"DSD{rate * 32 // 44100} {layout}"
    return f"PCM {rate / 1000:g} kHz / 24-bit {layout}"


# ---- Screen ----------------------------------------------------------------
class Screen:
    """Draws in the picture that is not on show, then swaps."""
    PAN, BLANK = 0x4606, 0x4611

    def __init__(self, path="/dev/fb0"):
        self.fd = os.open(path, os.O_RDWR)
        self.var = bytearray(160)
        fcntl.ioctl(self.fd, 0x4600, self.var)          # FBIOGET_VSCREENINFO
        xres, yres, xv, yv = struct.unpack_from("4I", self.var)
        if (xres, yres, xv, yv) != (W, H, W, 2 * H):
            raise RuntimeError(f"unexpected screen {xres}x{yres} ({xv}x{yv})")
        self.mem = mmap.mmap(self.fd, W * H * 4 * 2)
        self.front = struct.unpack_from("I", self.var, 20)[0] // H
        self.missed = (0, 0, W, H)                      # what the hidden picture lacks
        self.lit = None
        self.blank()

    def show(self, image, box=None):
        box = box or (0, 0, W, H)
        m = self.missed
        x0, y0, x1, y1 = min(box[0], m[0]), min(box[1], m[1]), max(box[2], m[2]), max(box[3], m[3])
        back = 1 - self.front
        data, n = image.crop((x0, y0, x1, y1)).tobytes("raw", "BGRX"), (x1 - x0) * 4
        at = ((back * H + y0) * W + x0) * 4
        if n == W * 4:
            self.mem[at:at + len(data)] = data
        else:
            for i in range(y1 - y0):
                self.mem[at + i * W * 4:at + i * W * 4 + n] = data[i * n:(i + 1) * n]
        struct.pack_into("I", self.var, 20, back * H)
        try:
            fcntl.ioctl(self.fd, self.PAN, self.var)
        except OSError as e:                            # no pixel clock; try again later
            log.warning("page flip: %s", e)
            self.missed = (0, 0, W, H)
            return False
        self.front, self.missed = back, box
        if not self.lit:
            fcntl.ioctl(self.fd, self.BLANK, 0)
            self.lit = True
        return True

    def blank(self):
        if self.lit is not False:
            fcntl.ioctl(self.fd, self.BLANK, 4)
            self.lit = False


# ---- Main loop -------------------------------------------------------------
class Player:
    def __init__(self, conf, screen):
        self.conf, self.screen = conf, screen
        self.changed = threading.Event()
        self.stop = False
        self.api = None
        self.art = {}                                   # image key -> data, the last few
        self.art_retry = 0
        self.picture = None                             # Picture on screen
        self.notice = None                              # text on screen
        self.signal = ""
        self.still_since, self.still_kind = time.monotonic(), None

    # -- Roon --
    def connect(self):
        tokens = load_tokens()
        core = discover(self.conf["server"], known=tokens)
        if not core:
            return False
        host, port, core_id = core
        log.info("Roon Server at %s:%s", host, port)
        self.api = Api(tokens.get(core_id), host, port, self.changed)
        self.core_key = core_id
        return True

    def artwork(self, key):
        if not key:
            return None
        if key not in self.art and time.monotonic() >= self.art_retry:
            try:
                url = self.api.get_image(key, "fit", render.ART, render.ART) + "&format=image/jpeg"
                with urllib.request.urlopen(url, timeout=4) as r:
                    data = r.read(8 << 20)
                while len(self.art) >= 4:
                    self.art.pop(next(iter(self.art)))
                self.art[key] = data
            except (OSError, ValueError) as e:
                log.warning("artwork: %s", e)
                self.art_retry = time.monotonic() + 10
        return self.art.get(key)

    # -- Drawing --
    @staticmethod
    def shift():
        """A slow walk around a small square, so that no edge stays put."""
        steps = [(0, 0), (SHIFT, 0), (SHIFT, SHIFT), (0, SHIFT), (-SHIFT, SHIFT), (-SHIFT, 0),
                 (-SHIFT, -SHIFT), (0, -SHIFT), (SHIFT, -SHIFT)]
        return steps[int(time.monotonic() // SHIFT_EVERY) % len(steps)]

    def still(self, kind):
        """Seconds for which nothing has been playing, in this same way."""
        now = time.monotonic()
        if kind != self.still_kind:
            self.still_kind, self.still_since = kind, now
        return now - self.still_since

    def say(self, *lines):
        if self.still(lines) > BLACK_STILL:
            self.screen.blank()
        elif self.notice != (lines, self.screen.lit):
            log.info("%s", " ".join(lines))
            self.screen.show(render.message(lines))
            self.notice, self.picture = (lines, True), None

    def black(self):
        self.screen.blank()
        self.picture = self.notice = None

    def draw(self, now, seek):
        self.notice = None
        if self.picture is None or self.picture.now != now or not self.screen.lit:
            pic = Picture(now)
            pic.progress(seek)
            self.picture = pic if self.screen.show(pic.image) else None
        elif (box := self.picture.progress(seek)):
            if not self.screen.show(self.picture.image, box):
                self.picture = None

    # -- One step; returns how long to sleep --
    def step(self):
        if self.api and self.api.lost:
            log.warning("connection to the Roon Server lost")
            old, self.api = self.api, None
            old.stop()
        if not self.api:
            if not self.connect():
                self.say("Looking for the Roon Server", "Check that it is running and on the same network")
                return 5
            self.changed.wait(3)
        if not self.api.ready:
            if self.api.connected:
                self.say("Waiting for approval in Roon",
                         f"Open Settings > Extensions and enable “{APP['display_name']}”")
            return 1
        if self.api.token:
            save_token(self.api.core_id, self.api.token)
            if self.core_key != self.api.core_id:       # address given, identity unknown
                save_token(self.core_key, self.api.token)

        zone = self.api.find_zone(self.conf["zone"])
        if zone is None:
            names = ", ".join(self.api.zone_names()) or "none"
            self.say(f"Roon has no zone called “{self.conf['zone']}”",
                     "Enable the device in Roon, or set its name in screen.conf on the SD card",
                     f"Zones now: {names}")
            return 2
        state, np = zone.get("state"), zone.get("now_playing")
        if state in ("playing", "loading") and np:
            self.still(None)
            paused = False
        elif state == "paused" and np:
            if self.still("paused") > BLACK_STILL:
                self.black()
                return 1
            paused = True
        else:                                           # stopped: last picture, dimmed
            if self.still("stopped") > BLACK_STOPPED or self.picture is None:
                self.black()
                return 1
            now = self.picture.now
            self.draw(Now(**{**now.__dict__, "paused": True, "shift": self.shift()}), self.last_seek)
            return 1
        self.signal = read_signal() or self.signal
        text = np.get("three_line") or {}
        seek = zone.get("seek_position")
        self.last_seek = seek
        self.draw(Now(title=text.get("line1") or "", artist=text.get("line2") or "",
                      album=text.get("line3") or "", signal=self.signal, length=np.get("length"),
                      paused=paused, art=self.artwork(np.get("image_key")), shift=self.shift()), seek)
        return 1

    last_seek = None

    def run(self):
        while not self.stop:
            self.changed.clear()
            try:
                delay = self.step()
            except Exception:                           # keep going whatever Roon sends
                log.exception("unexpected error")
                delay = 5
            if not self.stop:
                self.changed.wait(delay)
                time.sleep(0.05)                        # let a burst of changes arrive
        if self.api:
            self.api.stop()
        self.screen.blank()


def main():
    logging.basicConfig(level=logging.INFO, format="%(message)s", stream=sys.stderr)
    logging.getLogger("roonapi").propagate = False
    conf = read_conf()
    screen = Screen(os.environ.get("SCREEN_FB", "/dev/fb0"))
    if conf["screen"].lower() in ("off", "no", "0", "false"):
        log.info("switched off in the settings")
        return
    player = Player(conf, screen)

    def finish(*_):
        player.stop = True
        player.changed.set()
    signal.signal(signal.SIGTERM, finish)
    signal.signal(signal.SIGINT, finish)
    log.info("following “%s”", conf["zone"])
    player.run()


if __name__ == "__main__":
    main()
