# Register map

## Audio

Base address `0x43C00000` (PS7 GP0), 32-bit registers. Interrupt: `IRQ_F2P[0]`, level high.

| Offset | Name | Access | Meaning |
|---|---|---|---|
| 0x00 | ID | R | `0x52414844` ("RAHD") |
| 0x04 | VERSION | R | `0x00010000` |
| 0x08 | CTRL | RW | 0 audio on, 1 DMA run, 2 flush, 3 built-in tone |
| 0x0C | STATUS | R | 0 clocks locked, 1 receiver detected, 2 flush done, 3 DMA busy |
| 0x10 | IRQ_EN | RW | one enable bit per source below |
| 0x14 | IRQ_STAT | W1C | 0 period, 1 hot plug, 2 underrun, 3 bus error, 4 packet queue overflow |
| 0x18 | FMT | RW | see below |
| 0x1C | N | RW | clock regeneration N |
| 0x20 | CTS | RW | clock regeneration CTS |
| 0x24 | MODULUS | RW | PCM `128 * CTS`, DSD `56 * CTS` |
| 0x28 | SLOTS | RW | 4 bits per HDMI slot: source channel, or 8 for silence |
| 0x2C | PREROLL | RW | silent packets sent before data is consumed |
| 0x30 | BASE | RW | buffer address, 4 KB aligned |
| 0x34 | SIZE | RW | buffer bytes, multiple of 128 |
| 0x38 | PERIOD | RW | bytes between period interrupts, multiple of 128 |
| 0x3C | POS | R | offset of the next byte to be fetched |
| 0x40 | LEVEL | R | 64-bit words waiting in the FIFO |
| 0x44 | TARGET | RW | fetch whenever LEVEL is below this |
| 0x48 | UNDERRUNS | R | count since reset |

FMT fields: 0 DSD, 1 layout (more than 2 channels), 5:2 subpackets present, 9:6 channels in
memory, 12:10 channel count minus 1, 15:13 InfoFrame sample frequency (DSD only), 19:16 channel
status sample frequency, 27:20 speaker allocation (CA).

### Rules for software
- Change FMT, N, CTS, MODULUS, SLOTS and PREROLL only while CTRL bit 0 is clear.
- Change BASE, SIZE and PERIOD only while flush is set and STATUS bit 3 is clear.
- Flushing with audio left on keeps packets flowing, so the receiver stays locked across a seek.
- Clearing "DMA run" lets the FIFO play out, then sends silence.

## Screen

Base address `0x43C01000`, 32-bit registers, whole-word writes only. Interrupt: `IRQ_F2P[1]`, level
high.

| Offset | Name | Access | Meaning |
|---|---|---|---|
| 0x00 | ID | R | `0x52415343` ("RASC") |
| 0x04 | VERSION | R | `0x00010000` |
| 0x08 | CTRL | RW | 0 picture on; off gives black and reads no memory |
| 0x0C | STATUS | R | 0 clocks locked, 1 new BASE not taken up yet, 2 memory reads in flight |
| 0x10 | IRQ_EN | RW | one enable bit per source below |
| 0x14 | IRQ_STAT | W1C | 0 frame, 1 late, 2 bus error |
| 0x18 | BASE | RW | picture address, 128-byte aligned |
| 0x1C | LATE | R | frames cut short because memory was too slow, since reset |

The picture is 1280x720, 4 bytes per pixel (blue, green, red, unused), 5120 bytes per line, full
range; the hardware converts it to limited range. BASE is taken up at the start of vertical
blanking, after the last read of the old picture; the frame interrupt follows, and the old picture
is then free. After clearing CTRL, memory is untouched once STATUS bit 2 reads 0.
