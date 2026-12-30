# Roon endpoint for the Arty Z7 and HelloFPGA boards

Plays Roon through a Zynq board's HDMI output: PCM in 2, 6 or 8 channels up to 192 kHz / 24-bit, and
native DSD64 in stereo and 5.1. Roon Bridge runs on Debian 12; the ALSA driver and the
SystemVerilog HDMI transmitter are in this repository.

    Roon Bridge -> ALSA (driver/) -> DDR ring buffer -> AXI reader -> FIFO -> HDMI packets (rtl/) -> receiver

The picture is 720p60 and shows what is playing. Audio timing is divided from the pixel clock, so N
and CTS are exact and the board sets the pace. All clocks in the FPGA come from the processor's 100 MHz
FCLK_CLK0, so the design needs no clock pin on the board.

Status: working on an Arty Z7-20 with a Denon AVR-X4800H. Roon plays stereo and multichannel, in
both PCM and native DSD. The now-playing screen, the Arty Z7-10 build, the HelloFPGA port and the
clocks taken from the processor are new and have only been tested in simulation and emulation.

## Boards

- **Arty Z7-20 and Z7-10** (Digilent). One SD image works on both.
- **HelloFPGA** (its maker also calls it HelloZynq; XC7Z020). It needs its own SD image: its memory is
  wired differently, so an Arty card does not boot on it, nor the other way round.

The audio and picture parts of the FPGA design, the drivers, Debian and the programs are the same on
all of them. The differences:

| | Arty Z7 | HelloFPGA |
|---|---|---|
| Chip | XC7Z020 or XC7Z010, CLG400, speed grade -1 | XC7Z020, CLG484, speed grade -2 |
| Processor clock | 50 MHz crystal, runs at 650 MHz | 33.33 MHz crystal, runs at 667 MHz |
| Memory | 512 MB, 32 bits wide | 512 MB, 16 bits wide, so about half the bandwidth |
| Ethernet | PHY wired to the processor | PHY wired to the FPGA, through a GMII to RGMII converter in the player design |
| Serial console | works from power-up | wired through the FPGA: silent until U-Boot has loaded the player design, and with the tone test always |
| U-Boot prompt | press a key within a second | none: U-Boot starts the system at once, as the serial input means nothing yet |
| HDMI signals | wired directly | through capacitors, with pull-ups on the board |
| Receiver's capabilities (EDID) | read | read on V2.0 boards; V1.0 boards lack the wiring, so every format is offered |
| Receiver detection | works | works on V2.0 boards; V1.0 boards always report a receiver |
| LEDs, player | 0 clocks locked, 1 receiver detected, 2 picture clock running (blinks), 3 bus clock running (blinks) | 1 picture clock running (blinks), 2 receiver detected |
| Tone test: next format | BTN0 | KEY1 (on V1.0 boards the two keys may be swapped) |
| Tone test: one channel at a time | SW0 up | hold KEY2 |
| Tone test: LEDs | four show the format number; LED4 clocks locked, LED5 receiver detected | 1 clocks locked, 2 receiver detected |
| USB host port | yes | no |
| Boot from the SD card | jumper on SD | both boot switches off, towards the numbers 1 and 2 |

A HelloFPGA V2.0 board has "V2.0" printed near the chip; without it, the board is V1.0, whose printed
boot switch positions are wrong. In Roon the device is called "Arty HDMI" on every board.

Pins and settings for the HelloFPGA board come from its maker's schematic and examples at
<https://gitee.com/GLSZ/LXB-ZYNQ>.

## Build

    tb/run.sh                    # simulate: pacer, whole core, screen, pin level
    vivado/build.sh top_tone     # stand-alone test design, for the Arty Z7-20 and Z7-10
    vivado/build.sh top_player   # player design, for both
    linux/build.sh               # U-Boot, kernel, driver, Debian, SD image (needs Docker)
    linux/build.sh tone          # SD image of the tone test, after the two steps above
    linux/qemu-test.sh           # boot the SD image in QEMU, test the drivers, screen and Roon Bridge
    linux/build.sh screentest    # test the screen program against an imitation Roon Server

That is for the Arty Z7; U-Boot loads the design that matches the chip. For the HelloFPGA board:

    vivado/build.sh top_tone hellofpga
    vivado/build.sh top_player hellofpga
    BOARD=hellofpga linux/build.sh          # results in build/out/hellofpga
    BOARD=hellofpga linux/build.sh tone
    BOARD=hellofpga linux/qemu-test.sh

With both boards, the kernel, driver and rootfs steps need to run only once.

Log in on the serial console or over SSH as user `roon`, password `roon`, who can use `sudo`. Root
cannot log in. The default password is public, so change it unless you trust everyone on your network:
run `passwd` on the board, or set these when building the image:

    ROOT_PASSWORD=... linux/build.sh image                         # another password for roon
    SSH_KEY="$(cat ~/.ssh/id_ed25519.pub)" linux/build.sh image    # also let roon log in with this key

The first boot grows the root file system to fill the card.

If the processor settings in `vivado/` change, copy `ps7_init_gpl.[ch]` from
`build/top_player_7020/ip/player_ps7/` to `linux/arty/` (or from `build/top_player_hellofpga/` to
`linux/hellofpga/`) and rebuild U-Boot.

## First hardware test: tones, no Linux

Connect HDMI out (on the Arty, the port marked TX) to the receiver. Then either write
`build/out/tone_sdcard.img` (for the HelloFPGA board, `build/out/hellofpga/tone_sdcard.img`) to a
microSD card, set the board to boot from SD and power up. Or, on the Arty, set the jumper to JTAG,
connect USB to the PC and run (after building both designs, because it uses the player's processor
settings):

    vivado/program_tone.sh

Colour bars should appear. BTN0 (KEY1 on the HelloFPGA board) steps through the formats, starting at
0; the Arty's LEDs show the number:

0. PCM stereo 48 kHz
1. PCM stereo 44.1 kHz
2. PCM stereo 192 kHz
3. PCM 5.1 96 kHz
4. PCM 7.1 48 kHz
5. PCM 7.1 192 kHz
6. DSD64 stereo
7. DSD64 5.1

With SW0 up (or KEY2 held), channels sound one at a time for two seconds each, in the order FL, FR,
RL, RR, FC, LFE, SL, SR. Start with the volume low.

## Player

Write `build/out/sdcard.img.xz` (for the HelloFPGA board, `build/out/hellofpga/sdcard.img.xz`) to a
microSD card, set the board to boot from SD, connect Ethernet and HDMI, and power up. In Roon, open
Settings > Audio, enable "Arty HDMI", then in its device setup choose Native for DSD playback and the
channel layout your receiver uses. For 5.1 DSD choose the 5.1 layout: with 7.1, Roon does not play it,
and the driver offers DSD only with 2 or 6 channels.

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
- `vivado/` build scripts, and each board's pins and processor settings (`arty*`, `hellofpga*`,
  `ps7_*`). `ps7_arty.tcl` is from Digilent's board files (MIT).
- `driver/` ALSA and framebuffer drivers. `screen/` now-playing program. `linux/` boot files (`arty/`
  and `hellofpga/` for one board each), image scripts, QEMU test.

## Licence

GPL-3.0, see `LICENSE`, except for files that carry their own notice: the kernel drivers and device
trees (GPL-2.0, as the kernel needs), `linux/*/ps7_init_gpl.[ch]` (Xilinx, GPL-2.0 or later) and
`vivado/ps7_arty.tcl` (Digilent, MIT). The build scripts download Roon Bridge, Debian, Linux, U-Boot and
the `roonapi` library, which have their own terms. This project is not affiliated with Roon Labs.
