"""Drive the serial console of the emulated board and check the results."""
import os, re, subprocess, sys, threading, time

p = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
buf, fails = "", []

def reader():
    global buf
    while (b := p.stdout.read1(4096)):
        buf += b.decode("utf8", "replace")
threading.Thread(target=reader, daemon=True).start()

def wait(pat, t):
    end = time.time() + t
    while time.time() < end:
        if (m := re.search(pat, buf)): return m
        if p.poll() is not None: break
        time.sleep(0.2)
    print(buf[-4000:]); print("TEST FAILED: timed out waiting for", pat); p.kill(); sys.exit(1)

count = 0
def run(cmd, t=60):
    """Runs a command between two numbered marks, so late console output cannot confuse it."""
    global buf, count
    count += 1; buf = ""
    p.stdin.write(f"echo BEG{count}; {cmd}; echo END{count}=$?=\n".encode()); p.stdin.flush()
    m = wait(rf"(?ms)^(?:\x1b\[\?2004l\r)?BEG{count}\r?$(.*?)END{count}=(\d+)=", t)
    return int(m[2]), m[1].replace("\r", "").strip()

def check(name, cmd, want=None, rc=0, t=60):
    code, text = run(cmd, t)
    ok = (code == rc if rc is not None else True) and (want is None or re.search(want, text, re.S))
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n     rc={code}\n{text}"))
    if not ok: fails.append(name)
    return text

password = os.environ.get("ROOT_PASSWORD") or "roon"
def send(text):
    global buf
    buf = ""; p.stdin.write((text + "\n").encode()); p.stdin.flush()
wait(r"roon-arty login: ", 300)
if re.search(r"root@roon-arty|automatic login", buf): fails.append("console logs in by itself")
time.sleep(5); send("roon"); wait(r"Password: ", 60)
send(password); wait(r"roon@roon-arty:~\$ ", 120)
send("sudo -i"); wait(r"password for roon: ", 60)
send(password); wait(r"root@roon-arty:~# ", 60)
print("ok   console asks for a login, sudo asks for the password")
run("stty cols 200; dmesg -n 1; export TERM=dumb; systemctl stop roonbridge roon-screen")
check("kernel", "uname -r", r"6\.12.*-roon")
check("fixed MAC address", "cat /etc/systemd/network/eth.network.d/mac.conf; cat /sys/class/net/e*0/address", r"MACAddress=(02(?::\w\w){5}).*\1")
check("network gets an address", "for i in $(seq 60); do ip -4 -o addr show | grep 10.0.2 && break; sleep 1; done", "10\\.0\\.2\\.", t=120)
if os.environ.get("BOARD") == "hellofpga":
    check("board name", "tr -d '\\0' < /proc/device-tree/model", "HelloFPGA")
    check("Ethernet converter driver in use", "readlink /sys/bus/mdio_bus/devices/*:08/driver", "xgmiitorgmii")
check("root file system fills the card", "for i in $(seq 90); do [ -e /var/lib/root-grown ] && break; sleep 2; done; systemctl is-failed grow-root; df -m --output=size / | tail -1", r"inactive\s+3[6-9]\d\d$", t=240)
# --- SSH logins
def ssh(pw, user="roon"):
    run("cat > /tmp/pw <<'X'\n" + pw + "\nX\nprintf '#!/bin/sh\\ncat /tmp/pw\\n' > /tmp/ask; chmod +x /tmp/ask")
    return f"SSH_ASKPASS=/tmp/ask SSH_ASKPASS_REQUIRE=force ssh -o StrictHostKeyChecking=no -o NumberOfPasswordPrompts=1 {user}@127.0.0.1 'echo logged-in-$((40+2))' 2>&1"
check("SSH server starts", "for i in $(seq 90); do systemctl -q is-active ssh && exec 3<>/dev/tcp/127.0.0.1/22 && break; sleep 1; done 2>/dev/null; systemctl is-active ssh", "^active", t=120)
check("SSH accepts the password of user roon", ssh(password), "logged-in-42", t=120)
check("SSH refuses a wrong password", ssh(password + "x"), "Permission denied", rc=255, t=120)
check("SSH refuses root", ssh(password, "root"), "Permission denied", rc=255, t=120)
check("root has no password", "grep -c '^root:[*!]' /etc/shadow", "^1$")
# --- hardware path against the imitation registers
# real-time priority: hardware does not wait for its turn
run("chrt -f 50 /boot/fake_hw > /tmp/hw.log 2>&1 & sleep 1")
check("driver loads on hardware path", "modprobe roon_hdmi; sleep 1; dmesg | grep roon-hdmi", 'cannot read EDID.*ready')
def regs(dsd, ch, fs):
    """Expected registers, worked out from the HDMI 1.3a tables."""
    f48 = fs % 48000 == 0; cts = 74250 if f48 else 82500
    n = {44100: 6272, 88200: 12544, 176400: 25088, 48000: 6144, 96000: 12288, 192000: 24576}[fs]
    cs = {44100: 0, 48000: 2, 88200: 8, 96000: 10, 176400: 12, 192000: 14}[fs]
    sp, ca, slots = {2: (1, 0, "88888810"), 6: (7, 0x0b, "88324510"), 8: (15, 0x13, "32764510")}[ch]
    fmt = dsd | (ch > 2) << 1 | sp << 2 | ch << 6 | (ch - 1) << 10 | (2 if dsd else 0) << 13 | cs << 16 | ca << 20
    return f"fmt={fmt:07x} n={n} cts={cts} mod={cts * (56 if dsd else 128)} slots={slots} "
for dsd, ch, fs in [(0, 2, 44100), (0, 2, 48000), (0, 2, 192000), (0, 6, 88200), (0, 6, 96000), (0, 8, 176400), (0, 8, 192000), (1, 2, 44100), (1, 6, 44100)]:
    rate = fs * 2 if dsd else fs
    run(f"head -c {rate * ch * 4 * 2} /dev/urandom > /tmp/a; : > /tmp/hw.log")
    text = check(f"{'DSD' if dsd else 'PCM'} {ch} ch {fs}: registers", f"read S x < /proc/uptime; aplay -q -D hw:0,0 -t raw -f {'DSD_U32_BE' if dsd else 'S32_LE'} -c {ch} -r {rate} /tmp/a; read E x < /proc/uptime; echo ms=$((10#${{E/./}}0-10#${{S/./}}0)); cat /tmp/hw.log", re.escape(regs(dsd, ch, fs)))
    ms = int(re.search(r"ms=(\d+)", text)[1])
    if not 1900 < ms < 3500: fails.append(f"play time {ms}"); print("FAIL two seconds of audio took", ms, "ms")
check("same format keeps the link up", ": > /tmp/hw.log; aplay -q -D hw:0,0 -t raw -f DSD_U32_BE -c 6 -r 88200 /tmp/a; grep -c ctrl=3 /tmp/hw.log", "1")
check("no transfer faults", "dmesg | grep -c 'transfer fault'", "^0$", rc=1)
# --- screen
check("screen service waits without a screen", "systemctl show -p SubState roon-screen; cat /sys/fs/cgroup/system.slice/roon-screen.service/cpu.max 2>/dev/null; systemctl stop roon-screen; ls /dev/fb0", rc=None)
check("screen driver loads", "modprobe -r roon_screen; modprobe roon_screen; sleep 1; dmesg | grep roon-screen", "fb0 ready")
check("page flips, reads and writes", "python3 -B /boot/fb_check.py basic", "flips ok.*rate ok.*bounds ok")
check("audio keeps playing while the screen driver goes and comes", "aplay -q -D hw:0,0 -t raw -f DSD_U32_BE -c 6 -r 88200 -d 10 /dev/zero 2>/tmp/aplay.err & P=$!; sleep 1; for i in 1 2 3; do modprobe -r roon_screen && modprobe roon_screen; done; kill -0 $P && echo overlapped; wait $P; echo aplay=$? errors=$(wc -l < /tmp/aplay.err)", "overlapped.*aplay=0 errors=0")
check("driver cannot be removed while in use", "(exec 5<>/dev/fb0; modprobe -r roon_screen 2>&1)", "in use", rc=1)
run("(python3 -B /boot/fake_roon.py > /tmp/fr.log 2>&1 &); sleep 1; for i in $(seq 60); do curl -s http://127.0.0.1:9330/ctl?status && break; sleep 1; done; ctl() { curl -s http://127.0.0.1:9330/ctl?$1; }", 90)
check("screen service starts", "systemctl start roon-screen; for i in $(seq 60); do journalctl -u roon-screen -o cat | grep approval && break; sleep 1; done; systemctl is-active roon-screen", "^.*approval.*active", t=120)
print(check("sound comes first", "P=$(systemctl show -p MainPID --value roon-screen); C=/sys/fs/cgroup/system.slice/roon-screen.service; cat $C/cpu.max $C/cpu.idle $C/memory.max; chrt -p $P; ps -o ni,rss,time -p $P 2>/dev/null || grep VmRSS /proc/$P/status", "60000 100000\n1\n.*SCHED_IDLE"))
print(check("drawing time", "cd /opt/roon-screen; time python3 -c 'import time, render; t = time.time(); p = render.Picture(render.Now(\"Title\", \"Artist\", \"Album\")); print(\"draw\", time.time() - t); t = time.time(); p.image.tobytes(\"raw\", \"BGRX\"); print(\"convert\", time.time() - t)'", "draw"))
run("ctl approve; dmesg -C; chrt -f 20 aplay -q -D hw:0,0 -t raw -f DSD_U32_BE -c 6 -r 88200 -d 900 /dev/zero 2>/tmp/aplay.err & ctl play")
print(check("picture on screen", "for i in $(seq 40); do python3 -B /boot/fb_check.py art 220 30 30 && break; sleep 2; done", "art ok", t=240))
code, text = run("python3 -B /boot/fb_check.py export", 120)
m = re.search(r"JPEG:([A-Za-z0-9+/=\s]+):END", text)
if m: open("/w/build/qemu_screen.jpg", "wb").write(__import__("base64").b64decode("".join(m[1].split())))
check("picture exported", "true" if m else "false")
check("progress moves", "for i in 1 2 3 4 5; do python3 -B /boot/fb_check.py moving | grep ok && break; done", "moving ok", t=120)
check("no audio underruns with the screen running", "dmesg | grep -ci underrun; pgrep -c aplay", "^0\n1")
run("ctl stop; pkill aplay")
check("service stops and blanks", ": > /tmp/hw.log; time systemctl stop roon-screen; sleep 0.5; cat /tmp/hw.log; journalctl -u roon-screen -o cat | tail -5", "SCREEN on=0", t=120)
run("pkill -f fake_roon; modprobe -r roon_screen; pkill fake_hw")
check("driver unloads from hardware", "modprobe -r roon_hdmi")
# --- stub mode
check("driver loads in stub mode", "modprobe roon_hdmi stub=1; sleep 1; aplay -l; dmesg | tail -5", "Arty HDMI.*4 audio descriptors, mode mask 0xfffff")
print(check("ELD proc file", "cat '/proc/asound/card0/eld#0.0'", "monitor_name\\s+Stub AVR.*sad_count\\s+4.*sad3_coding_type\\s+\\[0x9\\]\\s+sad3_channels\\s+6"))
check("ELD control", "amixer -c0 contents | grep -A2 ELD", "BYTES")
print(check("offered parameters", "aplay -D hw:0,0 --dump-hw-params -f S32_LE -c 2 -r 48000 -d 1 /dev/zero 2>&1 | head -20", "DSD_U32_BE"))
gen = "head -c %d /dev/urandom > /tmp/a"
for ch in (2, 6, 8):
    for r in (44100, 48000, 88200, 96000, 176400, 192000):
        run(gen % (r * ch * 4))
        check(f"PCM {ch} ch {r}", f"aplay -q -D hw:0,0 -t raw -f S32_LE -c {ch} -r {r} /tmp/a")
for ch in (2, 6):
    run(gen % (88200 * ch * 4) + "; dmesg -C")
    check(f"DSD64 {ch} ch", f"aplay -q -D hw:0,0 -t raw -f DSD_U32_BE -c {ch} -r 88200 /tmp/a")
    check(f"  all {ch} channels seen", "dmesg | tail -5", f"DSD_U32_BE, {ch} channels.*signal: {hex(2**ch-1)}")
check("DSD 8 ch refused", "aplay -q -D hw:0,0 -t raw -f DSD_U32_BE -c 8 -r 88200 /tmp/a", rc=1)
check("DSD128 refused", "aplay -D hw:0,0 -t raw -f DSD_U32_BE -c 2 -r 176400 /tmp/a 2>&1", "got = 88200Hz")
check("16-bit PCM refused on hw", "aplay -q -D hw:0,0 -t raw -f S16_LE -c 2 -r 48000 /tmp/a", rc=1)
check("channel map", "amixer -c0 contents | grep -A4 'Channel Map'")
check("module unloads", "modprobe -r roon_hdmi && modprobe roon_hdmi stub=1")
check("Roon Bridge service starts", "systemctl start roonbridge; sleep 20; systemctl is-active roonbridge; systemctl stop roonbridge", "^active")
# Roon Bridge kills RAATServer if it is not up in about 6 seconds, which this
# single emulated core often misses. Start it directly to test device discovery,
# and hold open the control connection its parent would make, or it exits.
run("export ROON_DATAROOT=/tmp/rd ROON_ID_DIR=/tmp/rd; mkdir -p /tmp/rd; cd /opt/RoonBridge/Bridge; (./RAATServer > /tmp/rd/out 2>&1 &); for i in $(seq 90); do exec 3<>/dev/tcp/127.0.0.1/9004 && break; sleep 0.5; done 2>/dev/null", 120)
print(check("Roon Bridge sees the device", "for i in $(seq 40); do cat $(find /tmp/rd /var/roon -name 'RAATServer_log*.txt') < /dev/null | grep 'ADD hw' && break; sleep 3; done; pgrep -a RAAT; tail -n 3 /tmp/rd/RAATServer/Logs/RAATServer_log.txt", "ArtyHDMI.*eld_valid=1 monitor='Stub AVR'", t=300))
check("no kernel faults", "dmesg | grep -cE 'WARNING:|BUG:|Oops|Unhandled'", "^0$", rc=1)
print("TEST PASSED" if not fails else f"TEST FAILED: {fails}")
p.kill(); sys.exit(bool(fails))
