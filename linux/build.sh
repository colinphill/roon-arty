#!/usr/bin/env bash
# Usage: linux/build.sh [uboot] [kernel] [driver] [rootfs] [image]   (default: all five)
#        linux/build.sh tone      SD card with the tone test only; needs the uboot step and top_tone
#        linux/build.sh screentest   test the now-playing program
# Logins, for the image step. The user is roon, who has sudo; root cannot log in.
#   ROOT_PASSWORD   password for roon, on the serial console and over SSH (default: roon)
#   SSH_KEY         public key that lets roon log in over SSH
# Everything runs in the roon-arty-build container; results go to build/out.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [ ! -f /.dockerenv ]; then
  docker build -q -t roon-arty-build "$root/linux" >/dev/null
  mkdir -p "$root/build/src" "$root/build/out"
  for r in linux:linux-xlnx u-boot:u-boot-xlnx; do
    [ -d "$root/build/src/${r%%:*}" ] || git -c advice.detachedHead=false clone -q --depth 1 \
      -b xilinx-v2025.2 "https://github.com/Xilinx/${r##*:}" "$root/build/src/${r%%:*}"
  done
  steps=("$@"); [ $# -eq 0 ] && steps=(uboot kernel driver rootfs image)
  for s in "${steps[@]}"; do
    opts=(--user "$(id -u):$(id -g)")
    # The rootfs step needs its own user namespace to run ARM programs with
    # QEMU, without registering anything in the host kernel.
    [ "$s" = rootfs ] || [ "$s" = image ] && opts=(--cap-add SYS_ADMIN --security-opt seccomp=unconfined \
      --security-opt apparmor=unconfined --security-opt systempaths=unconfined)
    echo "== $s"
    docker run --rm "${opts[@]}" -e HOME=/tmp -e OWNER="$(id -u):$(id -g)" -e SSH_KEY -e ROOT_PASSWORD \
      -v "$root:/w" -w /w roon-arty-build linux/build.sh "$s"
  done
  exit
fi

export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
out=/w/build/out src=/w/build/src j=-j$(nproc)
case "$1" in
uboot)
  cd $src/u-boot
  cp /w/linux/zynq-arty-z7.dtsi /w/linux/zynq-arty-z7-uboot.dts arch/arm/dts/
  grep -q arty-z7 arch/arm/dts/Makefile || sed -i 's/zynq-zybo-z7.dtb/zynq-zybo-z7.dtb zynq-arty-z7-uboot.dtb/' arch/arm/dts/Makefile
  mkdir -p board/xilinx/zynq/zynq-arty-z7-uboot
  cp /w/linux/ps7_init_gpl.[ch] board/xilinx/zynq/zynq-arty-z7-uboot/
  make -s xilinx_zynq_virt_defconfig
  scripts/kconfig/merge_config.sh -m .config /w/linux/uboot.config >/dev/null
  make -s olddefconfig
  make -s $j DEVICE_TREE=zynq-arty-z7-uboot
  cp spl/boot.bin $out/BOOT.BIN; cp u-boot.img u-boot $out/ ;;

kernel)
  cd $src/linux
  cp /w/linux/zynq-arty-z7*.dts* arch/arm/boot/dts/xilinx/
  grep -q arty-z7 arch/arm/boot/dts/xilinx/Makefile || \
    sed -i 's/zynq-zybo-z7.dtb/zynq-zybo-z7.dtb zynq-arty-z7-roon.dtb/' arch/arm/boot/dts/xilinx/Makefile
  make -s xilinx_zynq_defconfig
  scripts/kconfig/merge_config.sh -m .config /w/linux/kernel.config >/dev/null
  make -s olddefconfig
  make -s $j LOCALVERSION=-roon zImage modules xilinx/zynq-arty-z7-roon.dtb
  rm -rf $out/modules; make -s INSTALL_MOD_PATH=$out/modules INSTALL_MOD_STRIP=1 LOCALVERSION=-roon modules_install
  cp arch/arm/boot/zImage $out/; cp arch/arm/boot/dts/xilinx/zynq-arty-z7-roon.dtb $out/roon.dtb ;;
driver)
  rm -rf /tmp/drv; cp -r /w/driver /tmp/drv
  make -s -C $src/linux M=/tmp/drv LOCALVERSION=-roon W=1 modules
  make -s -C $src/linux M=/tmp/drv INSTALL_MOD_PATH=$out/modules INSTALL_MOD_STRIP=1 LOCALVERSION=-roon modules_install
  cp /tmp/drv/roon_hdmi.ko /tmp/drv/roon_screen.ko $out/ ;;
rootfs) /w/linux/rootfs.sh ;;
image)  /w/linux/image.sh ;;
tone)   /w/linux/image_tone.sh ;;
screentest)
  cp -r /w/screen /tmp/s
  pip download -q --no-deps --require-hashes -r /tmp/s/requirements.txt -d /tmp/whl
  for w in /tmp/whl/*.whl; do python3 -m zipfile -e "$w" /tmp/s/lib; done
  python3 -B /tmp/s/test/test_service.py ;;
*) echo "unknown step $1" >&2; exit 1 ;;
esac
