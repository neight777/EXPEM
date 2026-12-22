<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

EXPEM is a programmable serial protocol emulator: a barrel core runs up to 8 threads,
each controlling 1 I/O unit, and the protocol lives in the program rather than in the
silicon. The design is being built in steps; this version contains the parts that
load the chip:

- **Host link**: an SPI target (mode 0, 16-bit words) sampled by the chip clock.
  Pins: `ui[0]` SCK, `ui[1]` CS_n, `ui[2]` MOSI, `uo[0]` MISO. SCK may run up to 1/6
  of the chip clock (10 MHz at 60 MHz).
- **Configuration registers**, written through the host link.
- **Instruction SRAM** (IHP 256x16 macro), written and read back through the host link.

Each transfer is a header word (thread [15:13], destination [12:11], read [10],
length [9:0]), an address word, then data. A read replies with a count word and then
the data. Destinations: 0 FIFO, 1 configuration, 2 SRAM, 3 status. Status word 0
reads `0xE701`.

## How to test

From the demo board's RP2350, drive `ui[0..2]` as an SPI controller (mode 0, SCK at
most 1/6 of the project clock) and read MISO on `uo[0]`. Leave every other RP2350 GPIO
as an input.

1. Read status: send `0x1C02, 0x0000, 0x0000, 0x0000, 0x0000`. The third word received
   is the count (2), then `0xE701` and `0x0000`.
2. Write words to the instruction SRAM with header `0x1000 | length` and the start
   address, then read them back with header `0x1400 | length`.

## External hardware

None for these tests: the RP2350 on the demo board is the host.
