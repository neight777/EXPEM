<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

Placeholder design (written in [Hardcaml](https://github.com/janestreet/hardcaml)) that exercises every pin:

- `uo[7:0]` repeats `ui[7:0]`, three clock cycles later (two input synchroniser stages and an output register).
  While `uio[4]` is high, the value is inverted.
- `uio[3:0]` are outputs driven by a free-running 4-bit counter, cleared by reset.
- `uio[7:4]` are inputs; only `uio[4]` is used.

## How to test

Reset the design, set `ui[7:0]` and read the same value on `uo[7:0]`. Pull `uio[4]` high to see it inverted. Watch
`uio[3:0]` count up on every clock.

## External hardware

None.
