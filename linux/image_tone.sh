#!/bin/bash
# Assemble tone_sdcard.img in the board's output folder (the argument): one FAT partition with U-Boot and the
# stand-alone tone design. No Linux.
set -euo pipefail
out=$1; img=$out/tone_sdcard.img; t=/tmp/tone; mkdir -p $t
mkimage -A arm -T script -C none -d /w/linux/boot_tone.cmd $t/boot.scr >/dev/null
truncate -s 64M $t/boot.fat; mkfs.vfat -F 32 -n TONE $t/boot.fat >/dev/null
mcopy -i $t/boot.fat $out/BOOT.BIN $out/u-boot.img $t/boot.scr ::
if [ $BOARD = hellofpga ]; then
  mcopy -i $t/boot.fat /w/build/top_tone_hellofpga/top_tone.bit ::tone_7020.bit
else
  for chip in 7020 7010; do mcopy -i $t/boot.fat /w/build/top_tone_$chip/top_tone.bit ::tone_$chip.bit; done
fi
rm -f $img; truncate -s 66M $img
printf 'label: dos\nstart=1MiB, size=64MiB, type=c, bootable\n' | sfdisk -q $img
dd if=$t/boot.fat of=$img bs=1M seek=1 conv=notrunc status=none
sfdisk -l $img | tail -2
mdir -i $img@@1M ::
