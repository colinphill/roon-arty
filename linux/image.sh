#!/bin/bash
# Assemble sdcard.img and sdcard.img.xz in the board's output folder (the argument): a
# 64 MB FAT boot partition and an ext4 root with a little free space, which grows to fill the card on first boot.
# Uses no loop devices or mounts.
set -euo pipefail
out=/w/build/out; bout=$1; img=$bout/sdcard.img; t=/tmp/img; mkdir -p $t/r
boot_mb=64
truncate -s ${boot_mb}M $t/boot.fat; mkfs.vfat -F 32 -n BOOT $t/boot.fat >/dev/null
mkimage -A arm -T script -C none -d /w/linux/boot.cmd $t/boot.scr >/dev/null
mcopy -i $t/boot.fat $bout/BOOT.BIN $bout/u-boot.img $t/boot.scr $out/zImage $bout/roon.dtb /w/screen/screen.conf ::
if [ $BOARD = hellofpga ]; then
  mcopy -i $t/boot.fat /w/build/top_player_hellofpga/top_player.bit ::player_7020.bit
else
  for chip in 7020 7010; do mcopy -i $t/boot.fat /w/build/top_player_$chip/top_player.bit ::player_$chip.bit; done
fi
tar -C $t/r -xpf $out/rootfs.tar
# The modules may be newer than the root file system
rm -rf $t/r/lib/modules; cp -a $out/modules/lib/modules $t/r/lib/; chown -R 0:0 $t/r/lib/modules
# Logins are for the user roon; root has none (see rootfs.sh)
if [ -n "${SSH_KEY:-}" ]; then
  h=$t/r/home/roon/.ssh; install -d -m 700 $h; printf '%s\n' "$SSH_KEY" > $h/authorized_keys
  chmod 600 $h/authorized_keys; chown -R 1000:1000 $h
  echo "SSH key added for user roon"
fi
[ -n "${ROOT_PASSWORD:-}" ] || echo 'note: ROOT_PASSWORD not set, so user roon has the default password "roon"'
printf '%s\n' "${ROOT_PASSWORD:-roon}" | openssl passwd -6 -stdin | python3 -c '
import sys
p, h = sys.argv[1], sys.stdin.read().strip()
rows = [l.split(":") for l in open(p).read().splitlines()]
user = [r for r in rows if r[0] == "roon"]
assert len(user) == 1 and h.startswith("$6$")
user[0][1] = h
open(p, "w").write("".join(":".join(r) + "\n" for r in rows))' $t/r/etc/shadow
# Contents plus room for file system overhead and about 100 MB free
size_mb=${ROOT_MB:-$(( $(du -sm $t/r | cut -f1) + 160 ))}
truncate -s ${size_mb}M $t/root.ext4
# Block and inode sizes to suit the grown file system, which may reach 2 TB
mke2fs -q -t ext4 -L root -b 4096 -i 16384 -J size=16 -E resize=$((2 << 28)) -d $t/r $t/root.ext4
rm -f $img; truncate -s $((1 + boot_mb + size_mb + 1))M $img
printf 'label: dos\nstart=1MiB, size=%sMiB, type=c, bootable\nstart=%sMiB, size=%sMiB, type=83\n' \
  $boot_mb $((1 + boot_mb)) $size_mb | sfdisk -q $img
dd if=$t/boot.fat  of=$img bs=1M seek=1   conv=notrunc,sparse status=none
dd if=$t/root.ext4 of=$img bs=1M seek=$((1 + boot_mb)) conv=notrunc,sparse status=none
xz -T0 -c $img > $img.xz
chown "$OWNER" $img $img.xz $out/rootfs.tar
sfdisk -l $img | tail -3
