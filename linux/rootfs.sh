#!/bin/bash
# Build the Debian root file system as build/out/rootfs.tar. Runs inside the
# build container (see build.sh).
set -euo pipefail
out=/w/build/out
if [ "${1:-}" != inner ]; then
  # A private user namespace gets its own binfmt_misc, so ARM emulation is
  # registered here and nowhere else.
  echo root:0:65536 > /etc/subuid; echo root:0:65536 > /etc/subgid
  exec unshare --user --map-users=0,0,65536 --map-groups=0,0,65536 --setuid 0 --setgid 0 \
    --mount --pid --fork "$0" inner
fi
mount -t binfmt_misc none /proc/sys/fs/binfmt_misc
magic='\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00'
mask='\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff'
echo ":arm:M::$magic:$mask:/usr/bin/qemu-arm-static:F" > /proc/sys/fs/binfmt_misc/register

pkgs=systemd-sysv,systemd-resolved,systemd-timesyncd,dbus,udev,kmod,openssh-server,iproute2,iputils-ping
pkgs+=,alsa-utils,libasound2,libicu72,libssl3,libstdc++6,ca-certificates,curl,bzip2,avahi-daemon,libnss-mdns
pkgs+=,i2c-tools,ethtool,less,nano,python3,python3-pil,libraqm0,fdisk,sudo
# Leave out manuals, translations and the USB/PCI hardware database, but keep the licences.
# dpkg on the board remembers this, so upgrades leave them out too.
slim=()
for p in /usr/share/man /usr/share/info /usr/share/doc /usr/share/locale /lib/udev/hwdb.d /usr/lib/udev/hwdb.d; do
  slim+=(--dpkgopt="path-exclude=$p/*")
done
slim+=(--dpkgopt='path-include=/usr/share/doc/*/copyright' --dpkgopt='path-include=/usr/share/locale/locale.alias')
rm -rf /tmp/r
mmdebstrap --mode=root --variant=minbase --architectures=armhf --skip=check/qemu \
  "${slim[@]}" --include="$pkgs" bookworm /tmp/r \
  "deb http://deb.debian.org/debian bookworm main" \
  "deb http://deb.debian.org/debian bookworm-updates main" \
  "deb http://security.debian.org/debian-security bookworm-security main"

cp -a $out/modules/lib/modules /tmp/r/lib/
kver=$(ls /tmp/r/lib/modules); depmod -b /tmp/r "$kver"

echo roon-arty > /tmp/r/etc/hostname
echo "127.0.1.1 roon-arty" >> /tmp/r/etc/hosts
printf '/dev/mmcblk0p2 / ext4 defaults,noatime 0 1\n/dev/mmcblk0p1 /boot vfat defaults,noatime 0 2\n' > /tmp/r/etc/fstab
printf 'roon_hdmi\nroon_screen\n' > /tmp/r/etc/modules-load.d/roon.conf
printf '[Match]\nName=eth0 end0\n[Network]\nDHCP=yes\n' > /tmp/r/etc/systemd/network/eth.network
# U-Boot invents a new MAC address on every boot. Derive a fixed one from the
# machine ID so the board keeps its DHCP lease.
cat > /tmp/r/usr/local/sbin/fixed-mac <<'U'
#!/bin/sh
h=$(sha256sum /etc/machine-id | cut -c1-10 | sed 's/../:&/g')
mkdir -p /etc/systemd/network/eth.network.d
printf '[Link]\nMACAddress=02%s\n' "$h" > /etc/systemd/network/eth.network.d/mac.conf
U
chmod +x /tmp/r/usr/local/sbin/fixed-mac
cat > /tmp/r/etc/systemd/system/fixed-mac.service <<'U'
[Unit]
Description=Give the Ethernet port a fixed MAC address
DefaultDependencies=no
After=systemd-remount-fs.service systemd-machine-id-commit.service local-fs.target
Before=systemd-networkd.service
ConditionPathExists=!/etc/systemd/network/eth.network.d/mac.conf
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/fixed-mac
[Install]
WantedBy=systemd-networkd.service
U
# The image is only as big as its contents. On the first boot, grow the root
# partition and file system to fill the card. If power is lost halfway, the
# next mount replays the journal but keeps using the old size, and resizing
# again then crashes the kernel. So a check is made due until the job is done:
# it runs at the next boot, restarts the board, and the growth starts afresh.
cat > /tmp/r/usr/local/sbin/grow-root <<'U'
#!/bin/sh
set -e
tune2fs -c 1 -C 100 /dev/mmcblk0p2 >/dev/null; sync
echo ', +' | sfdisk -q --no-reread --no-tell-kernel -N 2 /dev/mmcblk0
partx -u --nr 2 /dev/mmcblk0
resize2fs /dev/mmcblk0p2
sync
tune2fs -c -1 -C 0 /dev/mmcblk0p2 >/dev/null
touch /var/lib/root-grown; sync
U
chmod +x /tmp/r/usr/local/sbin/grow-root
cat > /tmp/r/etc/systemd/system/grow-root.service <<'U'
[Unit]
Description=Grow the root file system to fill the card
ConditionPathExists=!/var/lib/root-grown
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/grow-root
[Install]
WantedBy=multi-user.target
U
ln -sf /run/systemd/resolve/stub-resolv.conf /tmp/r/etc/resolv.conf
# Quiet, steady playback: small journal, no swap churn on the card
mkdir -p /tmp/r/etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=50M\n' > /tmp/r/etc/systemd/journald.conf.d/size.conf

# One user, roon, with sudo. Root cannot log in anywhere. image.sh sets the
# password and adds an SSH key if asked.
chroot /tmp/r useradd -m -u 1000 -s /bin/bash -G sudo,adm,audio,video roon
chroot /tmp/r passwd -q -l root
printf 'PermitRootLogin no\nPasswordAuthentication yes\n' > /tmp/r/etc/ssh/sshd_config.d/login.conf
# Fresh host keys and machine ID on each board
rm -f /tmp/r/etc/ssh/ssh_host_*; : > /tmp/r/etc/machine-id
cat > /tmp/r/etc/systemd/system/ssh-hostkeys.service <<'U'
[Unit]
Description=Create SSH host keys
Before=ssh.service
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key
[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A
[Install]
WantedBy=multi-user.target
U

# Roon Bridge
curl -sfL https://download.roonlabs.net/builds/RoonBridge_linuxarmv7hf.tar.bz2 | tar xj -C /tmp/r/opt
cat > /tmp/r/etc/systemd/system/roonbridge.service <<'U'
[Unit]
Description=Roon Bridge
After=network-online.target sound.target
Wants=network-online.target
[Service]
Type=simple
Environment=ROON_DATAROOT=/var/roon
Environment=ROON_ID_DIR=/var/roon
ExecStart=/opt/RoonBridge/start.sh
Restart=always
RestartSec=3
LimitRTPRIO=95
LimitMEMLOCK=infinity
[Install]
WantedBy=multi-user.target
U
mkdir -p /tmp/r/var/roon

# Now-playing screen
s=/tmp/r/opt/roon-screen; mkdir -p $s/lib $s/fonts
cp /w/screen/render.py /w/screen/roon_screen.py $s/
pip download -q --no-deps --require-hashes -r /w/screen/requirements.txt -d /tmp/whl
for w in /tmp/whl/*.whl; do python3 -m zipfile -e $w $s/lib; done
for f in $(cd /w/screen && python3 -B -c 'import render; print(*render.FAMILIES)'); do
  cp /usr/share/fonts/*/noto/$f-Regular.tt[fc] $s/fonts/
  [ $f = NotoSansCJK ] && continue    # 20 MB; those titles use the regular weight
  cp /usr/share/fonts/*/noto/$f-Bold.tt[fc] $s/fonts/ 2>/dev/null || true
done
chown -R 0:0 $s; chmod -R u=rwX,go=rX $s
chroot /tmp/r python3 -m compileall -q /opt/roon-screen
cp /w/screen/roon-screen.service /tmp/r/etc/systemd/system/

chroot /tmp/r systemctl enable grow-root roon-screen fixed-mac ssh-hostkeys roonbridge systemd-networkd systemd-resolved systemd-timesyncd avahi-daemon
echo "--- Roon Bridge self-check under emulation"
chroot /tmp/r bash -c 'cd /opt/RoonBridge && ./check.sh' || true
rm -rf /tmp/r/var/cache/apt/* /tmp/r/var/lib/apt/lists/*
tar -C /tmp/r --numeric-owner --exclude=./proc/* --exclude=./sys/* --exclude=./dev/* -cf /tmp/rootfs.tar .
cat /tmp/rootfs.tar > $out/rootfs.tar
du -sh /tmp/r | cut -f1
