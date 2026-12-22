# Project layout

Where each part of the design plan ("Protocol emulator ASIC: design reference"
board) lives. Roadmap steps are from board section 22.

## Hardware (Hardcaml, library `EXPEM`, folder `lib/`)

Each folder is a namespace (`lib/iounit/full/crc.ml` is `Iounit.Full.Crc`).
Each folder's `top.ml` wires that folder's blocks together, and `lib/project.ml`
(the chip top) instantiates those tops.

| Folder | Plan | Step | Contents |
|---|---|---|---|
| `lib/tt/` | TT pins, flow | 0 | Pins, top-level wrapper, simulation harness, I/O helpers (done) |
| `lib/ihp/` | SRAM | 0 | IHP SRAM macro wrapper and simulation model (done) |
| `lib/params.ml` | 2 | 0, 14 | Thread and unit counts, sizes |
| `lib/isa/` | 19 | 1 | `spec` (source of truth), `encode`, `decode` (RTL), `model` (golden reference) |
| `lib/hostlink/` | 8, 16 | 2 | `header` (transfer format), `spi_target`, `burst`, `top`; `spi_host` (software SPI host for tests) |
| `lib/config/` | 9 | 3 | `regmap` (source of truth), `registers` (RTL) |
| `lib/barrel/` | 3 | 4-5 | `imem`, `fetch`, `decode_regs`, `execute`, `commit`, `alu`, `context`, `slot_table`, `top` |
| `lib/crossbar/` | 7 | 6 | `pin_config`, `ddr_io`, `edge_events`, `ownership`, `top` |
| `lib/iounit/` | 4 | 7, 8, 10 | Common blocks, `tx_channel`, `rx_channel`, `top` |
| `lib/iounit/full/` | 5 | 11 | `crc`, `stuffing`, `line_coder`, `dpll`, `armed_response` |
| `lib/dmem/` | 3, 4, 16 | 9 | `schedule`, `fifo_store`, `routing`, `top` |

## Software

| Folder | Plan | Contents |
|---|---|---|
| `asm/lib/` | 10, 17, 18 | Assembler library `expem_asm`. Uses `EXPEM.Isa` and `EXPEM.Config` so the RTL and the assembler share 1 definition |
| `asm/bin/` | 10 | `dune exec asm/bin/expem_asm.exe -- ...` |
| `programs/` | 10, 12 | Example protocol programs (deliverable) |
| `host/` | 8, 16 | RP2350 host software and generated host library |

## Verification

| Folder | Runs with | Contents |
|---|---|---|
| `test/hardcaml/<block>/` | `make test-hardcaml` | Cyclesim expect tests, 1 sub-folder per `lib/` folder |
| `test/asm/` | `make test-hardcaml` | Assembler tests |
| `test/test*.py` | `make test-cocotb`, `make gl-test` | cocotb tests on the generated Verilog and the gate-level netlist |
| `test/models/` | (imported by cocotb tests) | Python protocol models |
| `formal/` | | Isolation and single-driver proofs |

## Documents (`docs/`)

`info.md` is the Tiny Tapeout datasheet. `architecture.md`, `isa.md`,
`language.md`, `host_link.md`, `verification.md` and `ai_usage.md` are the
competition write-up (empty for now).

## Flow (unchanged)

`info.yaml`, `src/` (generated Verilog, `config.json`, SRAM black box and PDN),
`bin/generate.ml`, `scripts/`, `Makefile`, `.github/`.
