# Build environment for U-Boot, the kernel, the driver and the SD image.
FROM debian:12
RUN apt-get update && apt-get install -y --no-install-recommends \
    crossbuild-essential-armhf build-essential bc bison flex libssl-dev libgnutls28-dev \
    device-tree-compiler python3 python3-setuptools python3-dev swig uuid-dev \
    git ca-certificates curl bzip2 xz-utils cpio kmod rsync file \
    mmdebstrap qemu-user-static qemu-system-arm uidmap \
    dosfstools mtools e2fsprogs fdisk u-boot-tools \
    python3-pil python3-pip fonts-noto-core fonts-noto-cjk \
  && rm -rf /var/lib/apt/lists/*
