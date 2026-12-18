<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

The design is written in [Hardcaml](https://github.com/janestreet/hardcaml) and drives IHP's
`RM_IHPSG13_1P_256x16_c2_bm_bist` SRAM macro (256 words of 16 bits). The interface follows the
[Tiny Tapeout CMOS5L SRAM example](https://github.com/TinyTapeout/ttihp-cmos5l-sram-example).

One command is sampled per rising clock edge:

| `ui[7:6]` | Command                                                  |
| --------- | -------------------------------------------------------- |
| `00`      | Read the word at the address register                    |
| `01`      | Set the address register to `uio[7:0]`                   |
| `10`      | Write `uio[7:0]` to the low byte of the addressed word   |
| `11`      | Write `uio[7:0]` to the high byte of the addressed word  |

`ui[0]` selects which byte of the last word read appears on `uo[7:0]` (0: low, 1: high). Inputs are registered, so a
command reaches the SRAM one clock edge after it is sampled. After a set-address command, the word is on `uo[7:0]`
after the third rising edge, counting the one that samples the command. Writes don't change `uo[7:0]`. While
`rst_n` is low, the SRAM is disabled and the address register is cleared.

## How to test

1. Reset the design.
2. Write a word: set the address (`ui[7:6]=01`, address on `uio`), then write the low byte (`10`) and the high byte
   (`11`), one per clock.
3. Read it back: set the address, issue read commands (`00`) for three clocks, and read `uo[7:0]` with `ui[0]` low,
   then high.

## External hardware

None.
