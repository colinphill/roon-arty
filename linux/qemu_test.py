"""Drive the serial console of the emulated board and check the results."""
import re, subprocess, sys, threading, time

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

def run(cmd, t=60):
    global buf
    buf = ""
    p.stdin.write(f"{cmd}; echo RC=$?=\n".encode()); p.stdin.flush()
    m = wait(r"RC=(\d+)=", t); time.sleep(0.2)
    text = buf.split("\n", 1)[1].split("RC=")[0].replace("\r", "").strip()
    return int(m[1]), text

def check(name, cmd, want=None, rc=0, t=60):
    code, text = run(cmd, t)
    ok = (code == rc if rc is not None else True) and (want is None or re.search(want, text, re.S))
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n     rc={code}\n{text}"))
    if not ok: fails.append(name)
    return text

wait(r"root@roon-arty:~# ", 300)
run("stty cols 200; dmesg -n 1; export TERM=dumb; systemctl stop roonbridge")
check("kernel", "uname -r", r"6\.12.*-roon")
check("fixed MAC address", "cat /etc/systemd/network/eth.network.d/mac.conf; cat /sys/class/net/e*0/address", r"MACAddress=(02(?::\w\w){5}).*\1")
# --- hardware path against the imitation registers
run("/boot/fake_hw > /tmp/hw.log 2>&1 & sleep 1")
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
check("driver unloads from hardware", "modprobe -r roon_hdmi")
run("pkill fake_hw")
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
