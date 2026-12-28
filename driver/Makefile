# Native build (stub testing):  make
# Board build:                  linux/build.sh driver
obj-m := roon_hdmi.o roon_screen.o
KDIR ?= /lib/modules/$(shell uname -r)/build
all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules
clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
