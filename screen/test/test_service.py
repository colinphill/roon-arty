"""Runs the service against fake_roon.py with a pretend screen, and checks what
it would show. python3 screen/test/test_service.py"""
import json, logging, os, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request
here = os.path.dirname(os.path.abspath(__file__))
tmp = tempfile.mkdtemp()
os.environ.update(SCREEN_CONF=tmp + "/screen.conf", STATE_DIRECTORY=tmp + "/state", SCREEN_SIGNAL=tmp + "/hw", SCREEN_BLACK_AFTER="4")
sys.path.insert(0, os.path.dirname(here))
import roon_screen as rs
logging.basicConfig(level=logging.INFO, format="      %(message)s", stream=sys.stdout)
logging.getLogger("roonapi").propagate = False
fails = []

def server():
    p = subprocess.Popen([sys.executable, here + "/fake_roon.py", "--no-tick"], stdout=subprocess.PIPE); p.stdout.readline(); return p
def ctl(cmd): return json.load(urllib.request.urlopen("http://127.0.0.1:9330/ctl?" + urllib.parse.quote(cmd)))
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond: fails.append(name)
def until(cond, t=12):
    end = time.time() + t
    while time.time() < end:
        try:
            if cond(): return True
        except Exception: pass
        time.sleep(0.1)
    return False
def hw(fmt=None, ch=2, rate=44100):
    open(tmp + "/hw", "w").write(f"access: MMAP_INTERLEAVED\nformat: {fmt}\nsubformat: STD\nchannels: {ch}\nrate: {rate} ({rate}/1)\n" if fmt else "closed\n")

class FakeScreen:
    """Two pictures with the same catching-up rule as the real one."""
    lit, shows, broken = False, [], False
    def show(self, image, box=None):
        if self.broken: return False
        self.image = image.copy(); self.shows.append(box); self.lit = True; return True
    def blank(self): self.lit = False
scr = FakeScreen()

open(tmp + "/screen.conf", "wb").write("\ufeff# comment\r\nZone =  arty hdmi \r\nserver =\r\nbogus\r\n".encode())
conf = rs.read_conf()
ok("settings file from Windows", conf == {"zone": "arty hdmi", "server": "", "screen": "on"})
ok("missing settings file", rs.read_conf("/nonexistent")["zone"] == "Arty HDMI")
for args, want in [((("DSD_U32_BE"), 6, 88200), "DSD64 5.1"), (("DSD_U32_BE", 2, 88200), "DSD64 stereo"), (("S32_LE", 8, 192000), "PCM 192 kHz / 24-bit 7.1"),
                   (("S32_LE", 2, 44100), "PCM 44.1 kHz / 24-bit stereo"), ((None,), None)]:
    hw(*args); ok(f"signal text: {want}", rs.read_signal() == want)

p = rs.Player(conf, scr)
threading.Thread(target=p.run, daemon=True).start()
now = lambda: p.picture.now
ok("says it is looking for the server", until(lambda: "Looking" in p.notice[0][0]))
srv = server()
ok("asks for approval, ignoring Roon Bridge", until(lambda: "approval" in p.notice[0][0], 20))
ctl("approve")
ok("black when nothing has played", until(lambda: p.api.ready and not scr.lit))
ok("approval saved", until(lambda: rs.load_tokens() == {"core-1": "token-123"}))
hw("DSD_U32_BE", 6, 88200); ctl("play")
ok("playing: words, format, artwork", until(lambda: (now().title, now().artist, now().album, now().signal, now().length) ==
   ("First Song", "The Testers", "Album One", "DSD64 5.1", 200) and now().art and scr.lit))
r, g, b = scr.image.getpixel((rs.render.ART_X + 20, rs.render.ART_Y + 20)); ok("artwork on screen", r > 180 and g < 70)
n = len(scr.shows); ctl("seek=100")
ok("progress redraws only the strip", until(lambda: len(scr.shows) == n + 1) and scr.shows[-1] is not None)
bar = scr.image.getpixel((p.picture.x + 200, p.picture.bar_y + 2)), scr.image.getpixel((p.picture.x + 400, p.picture.bar_y + 2))
ok("bar is half way", bar[0][0] > 200 and bar[1][0] < 110)
hw(); ctl("pause")
ok("paused: dimmed, format kept", until(lambda: now().paused and now().signal == "DSD64 5.1") and scr.image.getpixel((rs.render.ART_X + 20, rs.render.ART_Y + 20))[0] < 100)
time.sleep(5); ok("still lit when paused", scr.lit)
hw("S32_LE", 2, 96000); ctl("play"); ctl("next")
ok("next track", until(lambda: now().title == "二番目の曲" and not now().paused and now().signal.startswith("PCM 96")))
ok("position starts again", until(lambda: p.last_seek == 0))
ctl("next"); ok("no artwork, no length", until(lambda: now().title.startswith("A Much") and now().art is None and now().length is None))
ctl("group=Arty HDMI + 1"); time.sleep(1.5); ok("grouped zone still followed", now().title.startswith("A Much") and scr.lit)
ctl("next"); ctl("group=")
ok("back to the first track", until(lambda: now().title == "First Song"))
ctl("refuse"); ctl("drop")
ok("reconnects with the saved approval", until(lambda: ctl("status")["registers"][-1] == "token-123" and p.api and p.api.ready))
ctl("next"); ok("follows after reconnecting", until(lambda: now().title == "二番目の曲"))
srv.kill(); srv.wait()
ok("server gone is noticed", until(lambda: p.notice and "Looking" in p.notice[0][0], 20))
srv = server(); ctl("play")
ok("server restart", until(lambda: now().title == "First Song", 25))
scr.broken = True; ctl("next"); time.sleep(2); scr.broken = False
ok("recovers after failed page flips", until(lambda: now().title == "二番目の曲"))
ctl("stop"); ok("stopped: last picture dimmed", until(lambda: now().paused and now().title == "二番目の曲"))
ok("then black", until(lambda: not scr.lit, 7)); ctl("play"); ok("lit again on play", until(lambda: scr.lit and not now().paused))
ctl("rename=Lounge"); ok("missing zone is explained", until(lambda: "no zone" in p.notice[0][0] and "Kitchen" in p.notice[0][2]))
ctl("rename=Arty HDMI"); ok("zone comes back", until(lambda: now().title == "二番目の曲"))
d = rs.discover("127.0.0.1"); ok("server by address", d == ("127.0.0.1", 9330, "core-1"))
d = rs.discover("127.0.0.1:1234"); ok("server by address and port", d[:2] == ("127.0.0.1", 1234))
p.stop = True; p.changed.set(); time.sleep(1.5); ok("black on exit", not scr.lit)
srv.kill()
print("TEST PASSED" if not fails else f"TEST FAILED: {fails}")
sys.exit(bool(fails))
