# Load the FPGA first: the kernel driver reads its registers at start-up.
load mmc 0:1 0x04000000 top_arty.bit && fpga loadb 0 0x04000000 ${filesize}
load mmc 0:1 0x02000000 zImage
load mmc 0:1 0x03100000 roon.dtb
setenv bootargs console=ttyPS0,115200 root=/dev/mmcblk0p2 rootfstype=ext4 rw rootwait
bootz 0x02000000 - 0x03100000
