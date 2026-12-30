#!/bin/bash
# Boot the SD image in QEMU's Zynq machine and test the driver, both against an
# imitation of the FPGA registers and in stub mode, then start Roon Bridge.
# Run on the host: linux/qemu-test.sh, with BOARD=hellofpga for that board's image
# If the image was built with ROOT_PASSWORD, set it here too, or the test cannot log in.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [ ! -f /.dockerenv ]; then
  exec docker run --rm --user "$(id -u):$(id -g)" -e BOARD -e ROOT_PASSWORD -v "$root:/w" -w /w roon-arty-build linux/qemu-test.sh
fi
t=/tmp/q; mkdir -p $t; out=build/out bout=build/out
[ "${BOARD:-arty}" = hellofpga ] && bout=$out/hellofpga
# QEMU does not model the I2C controller, so there is no EDID on this path.
# Its Ethernet PHY is at address 7; the HelloFPGA board's is at 1.
# Its timers ignore the crystal frequency, so with 33.33 MHz in the device tree the emulated clock
# would run 1.5 times faster than the Arty's and leave the slow emulated processor less time per second.
# Its SD card erases block the whole machine, so Debian's weekly trim of free space, which starts at a
# random time, would stop it for many minutes: the trim is off here (and only here).
# The register block becomes a page of RAM served by fake_hw (see fake_hw.c)
dtc -q -I dtb -O dts $bout/roon.dtb | sed 's/@43c0/@1f00/; s/reg = <0x43c0\([01]\)000 0x1000>/reg = <0x1f00\1000 0x1000>/; /ddc-i2c-bus/d' \
  | sed '/ethernet-phy@1 {/,/};/ s/<0x0*1>/<7>/; s/ps-clk-frequency = <.*>/ps-clk-frequency = <50000000>/' \
  | dtc -q -I dts -O dtb -o $t/q.dtb -
cp --sparse=always $bout/sdcard.img $t/sd.img; truncate -s 4G $t/sd.img
arm-linux-gnueabihf-gcc -O2 -static -Wall -o $t/fake_hw linux/fake_hw.c
mcopy -i $t/sd.img@@1M $t/fake_hw screen/test/fake_roon.py screen/test/fb_check.py ::
python3 linux/qemu_test.py qemu-system-arm -M xilinx-zynq-a9 -m 512M -nographic -no-reboot \
  -kernel $out/zImage -dtb $t/q.dtb -drive file=$t/sd.img,if=sd,format=raw \
  -append "console=ttyPS0,115200 root=/dev/mmcblk0p2 ro fsck.repair=yes rootwait mem=448M systemd.log_color=0 modprobe.blacklist=roon_hdmi systemd.mask=fstrim.timer" -nic user
