#!/bin/bash
# Assemble build/out/sdcard.img: a 256 MB FAT boot partition and an ext4 root.
# Uses no loop devices or mounts.
set -euo pipefail
out=/w/build/out; img=$out/sdcard.img; t=/tmp/img; mkdir -p $t/r
size_mb=${ROOT_MB:-1800}
truncate -s 256M $t/boot.fat; mkfs.vfat -F 32 -n BOOT $t/boot.fat >/dev/null
bit=/w/build/top_arty/top_arty.bit
mcopy -i $t/boot.fat $out/BOOT.BIN $out/u-boot.img $out/boot.scr $out/zImage $out/roon.dtb $bit ::
tar -C $t/r -xpf $out/rootfs.tar
# The modules may be newer than the root file system
rm -rf $t/r/lib/modules; cp -a $out/modules/lib/modules $t/r/lib/; chown -R 0:0 $t/r/lib/modules
if [ -n "$SSH_KEY" ]; then
  install -d -m 700 $t/r/root/.ssh; echo "$SSH_KEY" > $t/r/root/.ssh/authorized_keys
  chmod 600 $t/r/root/.ssh/authorized_keys
else
  echo "note: no SSH key given, serial console login only"
fi
truncate -s ${size_mb}M $t/root.ext4
mke2fs -q -t ext4 -L root -O ^metadata_csum_seed,^orphan_file -d $t/r $t/root.ext4 2>/dev/null || \
  mke2fs -q -t ext4 -L root -d $t/r $t/root.ext4
rm -f $img; truncate -s $((1 + 256 + size_mb + 1))M $img
printf 'label: dos\nstart=1MiB, size=256MiB, type=c, bootable\nstart=257MiB, size=%sMiB, type=83\n' $size_mb | sfdisk -q $img
dd if=$t/boot.fat  of=$img bs=1M seek=1   conv=notrunc,sparse status=none
dd if=$t/root.ext4 of=$img bs=1M seek=257 conv=notrunc,sparse status=none
chown "$OWNER" $img $out/rootfs.tar
sfdisk -l $img | tail -3
