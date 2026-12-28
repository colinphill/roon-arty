"""Checks on the emulated or real board: fb_check.py basic | art R G B | moving | export"""
import base64, fcntl, io, mmap, os, struct, sys, time
from PIL import Image
W, H = 1280, 720
fd = os.open("/dev/fb0", os.O_RDWR)
def info():
    v = bytearray(160); fcntl.ioctl(fd, 0x4600, v); return v
def front(box=(0, 0, W, H)):
    v = info(); y = struct.unpack_from("I", v, 20)[0]
    os.lseek(fd, y * W * 4, 0); d = b""
    while len(d) < W * H * 4: d += os.read(fd, W * H * 4 - len(d))
    return Image.frombytes("RGB", (W, H), d, "raw", "BGRX").crop(box)
cmd = sys.argv[1]
if cmd == "basic":
    m = mmap.mmap(fd, W * H * 8); v = info()
    for i in range(2): m[i * W * H * 4:(i + 1) * W * H * 4] = bytes([10 + i, 20, 30, 0]) * (W * H)
    seen = []
    for i in range(60):
        struct.pack_into("I", v, 20, (i % 2) * H); fcntl.ioctl(fd, 0x4606, v); seen.append(front((0, 0, 1, 1)).getpixel((0, 0)) if i < 4 else None)
    print("flips ok" if seen[:4] == [(30, 20, 10), (30, 20, 11)] * 2 else seen)
    t = time.time()
    for i in range(30): fcntl.ioctl(fd, 0x40044620, struct.pack("I", 0))     # FBIO_WAITFORVSYNC
    t = time.time() - t                                   # 30 frames are half a second
    print("rate ok" if 0.45 < t < 2 else "rate %.2f" % t)
    bad = 0
    struct.pack_into("I", v, 20, 1)                       # half way between pictures
    try: fcntl.ioctl(fd, 0x4606, v)
    except OSError: bad += 1
    try: mmap.mmap(fd, W * H * 8 + 4096 * 64)
    except (OSError, ValueError): bad += 1
    os.lseek(fd, W * H * 8, 0)
    try: bad += os.write(fd, b"x") == 0
    except OSError: bad += 1
    print("bounds ok" if bad == 3 else f"bounds {bad}")
elif cmd == "art":
    want = tuple(map(int, sys.argv[2:5])); got = front().getpixel((90, 110)); print(got)
    print("art ok" if all(abs(a - b) < 25 for a, b in zip(want, got)) else "art wrong"); sys.exit("wrong" if max(abs(a - b) for a, b in zip(want, got)) >= 25 else 0)
elif cmd == "moving":
    a = front((660, 550, W, H)).tobytes(); time.sleep(4); b = front((660, 550, W, H)).tobytes(); print("moving ok" if a != b else "still")
elif cmd == "export":
    b = io.BytesIO(); front().save(b, "JPEG", quality=80); print("JPEG:" + base64.encodebytes(b.getvalue()).decode() + ":END")
