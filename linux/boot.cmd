# Load the FPGA first: the kernel drivers read its registers at start-up.
# U-Boot refuses a design made for another chip, so try the Z7-20's, then the Z7-10's.
if load mmc 0:1 0x04000000 player_7020.bit && fpga loadb 0 0x04000000 ${filesize}; then
  echo "Loaded the Arty Z7-20 design"
elif load mmc 0:1 0x04000000 player_7010.bit && fpga loadb 0 0x04000000 ${filesize}; then
  echo "Loaded the Arty Z7-10 design"
else
  echo "ERROR: no FPGA design loaded. There will be no sound or picture."
fi
load mmc 0:1 0x02000000 zImage
load mmc 0:1 0x03100000 roon.dtb
setenv bootargs console=ttyPS0,115200 root=/dev/mmcblk0p2 rootfstype=ext4 ro fsck.repair=yes rootwait
bootz 0x02000000 - 0x03100000
