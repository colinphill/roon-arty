# Roon endpoint for the Arty Z7

Plays Roon through the board's HDMI output: PCM in 2, 6 or 8 channels up to 192 kHz / 24-bit, and
native DSD64 in stereo and 5.1. Roon Bridge runs on Debian 12; the ALSA driver and the
SystemVerilog HDMI transmitter are in this repository.

    Roon Bridge -> ALSA (driver/) -> DDR ring buffer -> AXI reader -> FIFO -> HDMI packets (rtl/) -> receiver

The picture is 720p60 and shows what is playing. Audio timing is divided from the pixel clock, so N and CTS
are exact and the board sets the pace.

Status: working on an Arty Z7-20 with a Denon AVR-X4800H. Roon plays stereo and multichannel, in
both PCM and native DSD. The now-playing screen and the Arty Z7-10 build are new and have only been tested
in simulation and emulation.

## Build

    tb/run.sh                    # simulate: pacer, whole core, screen, pin level
    vivado/build.sh top_tone     # stand-alone test design, for the Z7-20 and Z7-10
    vivado/build.sh top_arty     # player design, for both
    linux/build.sh               # U-Boot, kernel, driver, Debian, SD image (needs Docker)
    linux/build.sh tone          # SD image of the tone test, after the two steps above
    linux/qemu-test.sh           # boot the SD image in QEMU, test the drivers, screen and Roon Bridge
    linux/build.sh screentest    # test the screen program against an imitation Roon Server

The SD images work on both boards: U-Boot loads the design that matches the chip.

Log in on the serial console or over SSH as user `roon`, password `roon`, who can use `sudo`. Root
cannot log in. The default password is public, so change it unless you trust everyone on your network:
run `passwd` on the board, or set these when building the image:

    ROOT_PASSWORD=... linux/build.sh image                         # another password for roon
    SSH_KEY="$(cat ~/.ssh/id_ed25519.pub)" linux/build.sh image    # also let roon log in with this key

The first boot grows the root file system to fill the card.

If the processor settings in `vivado/` change, copy `ps7_init_gpl.[ch]` from
`build/top_arty_7020/ip/arty_ps7/` to `linux/` and rebuild U-Boot.

## First hardware test: tones, no Linux

Connect HDMI out (the port marked TX) to the receiver. Then either write `build/out/tone_sdcard.img`
to a microSD card, set the boot jumper to SD and power up, or connect USB to the PC and run:

    vivado/program_tone.sh

Colour bars should appear. BTN0 steps through the formats and the LEDs show the number:

0. PCM stereo 48 kHz
1. PCM stereo 44.1 kHz
2. PCM stereo 192 kHz
3. PCM 5.1 96 kHz
4. PCM 7.1 48 kHz
5. PCM 7.1 192 kHz
6. DSD64 stereo
7. DSD64 5.1

With SW0 up, channels sound one at a time for two seconds each, in the order FL, FR, RL, RR, FC,
LFE, SL, SR. Start with the volume low.

## Player

Write `build/out/sdcard.img.xz` to a microSD card, set the boot jumper to SD, connect Ethernet and
HDMI, and power up. In Roon, open Settings > Audio, enable "Arty HDMI", then in its device setup
choose Native for DSD playback and the channel layout your receiver uses.

Useful checks over SSH or the serial console (115200 baud):

    cat /proc/asound/card0/eld#0.0             # what the receiver says it accepts
    cat /proc/asound/card0/pcm0p/sub0/hw_params  # what Roon is sending: look for DSD_U32_BE
    sudo dmesg | grep roon-hdmi

## Now-playing screen

The TV shows artwork, title, artist, album, progress and the format being sent. In Roon, open
Settings > Extensions and enable "Arty Now Playing" once.

Settings are in `screen.conf` on the card's boot partition, which any computer can edit:

- `zone`: the Roon zone to follow, "Arty HDMI" unless you renamed the device.
- `server`: the Roon Server's address, if it is not found by itself.
- `screen = off`: black picture.

It goes black 5 minutes after playback stops, or after 30 minutes paused. It runs at the lowest
priority with a CPU limit, so sound comes first. To look closer, or to switch it off:

    journalctl -u roon-screen
    cat /sys/bus/platform/devices/43c01000.hdmi-screen/late_frames    # should stay at 0
    sudo systemctl disable --now roon-screen

## Driver options

- `stub=1`: no hardware; logs the format and active channels an application sends.
- `ignore_edid=1`: offer every format whatever the receiver reports.
- `preroll_ms=300`: silence after a format change while the receiver locks.

## Layout

- `rtl/` transmitter, DMA, board tops. `docs/registers.md` has the register map.
- `tb/` testbenches. `hdmi_sink.sv` is an independent receiver with code tables taken from the
  text of the HDMI 1.3a specification.
- `vivado/` build scripts and constraints. `ps7_board.tcl` is from Digilent's board files (MIT).
- `driver/` ALSA and framebuffer drivers. `screen/` now-playing program. `linux/` boot files, image scripts, QEMU test.

## Licence

GPL-3.0, see `LICENSE`, except for files that carry their own notice: the kernel drivers and device
trees (GPL-2.0, as the kernel needs), `linux/ps7_init_gpl.[ch]` (Xilinx, GPL-2.0 or later) and
`vivado/ps7_board.tcl` (Digilent, MIT). The build scripts download Roon Bridge, Debian, Linux, U-Boot and
the `roonapi` library, which have their own terms. This project is not affiliated with Roon Labs.
