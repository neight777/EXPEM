# Protocol emulator ASIC: design reference

This file is the source of truth for the design. Read it before you change RTL,
the ISA definition, the assembler or the tests. When the design changes, update
this file in the same commit.

Target: Jane Street protocol emulator ASIC competition. Tiny Tapeout, IHP 130 nm
(CMOS5L), 32 tiles. RTL in Hardcaml. Deadline: **January 18, 2027, 11:59 pm AoE**.

---

## 1. Competition constraints

| Item | Value |
|---|---|
| Area | Up to 8×4 tiles (32 tiles), approximately 1.0 mm², approximately 1K logic cells per tile. Each winner gets a full 8×4 slot. |
| Pins | 24 digital pins: 8 inputs, 8 outputs, 8 bidirectional, plus `clk` and `rst_n`. No analog pads. |
| I/O speed | Approximately 10 ns round trip through pads and mux. Outputs approximately 66 MHz maximum (competition FAQ; estimate, no CMOS5L silicon yet). A 66 MHz square wave has 7.6 ns half-periods, so 8.3 ns pulses (section 3) are at the edge of this estimate. The generic Tiny Tapeout GPIO page gives 33 MHz out and 20 ns round trip, but those are SKY130 numbers. |
| Clock | From the RP2350 on the demo board: 60 MHz confirmed, 50% duty cycle, very low jitter, crystal accuracy (+92 ppm measured on 1 board). A dedicated oscillator on the clock pin is allowed (needed for 10BASE-T ±100 ppm). |
| Timing constraints | Custom SDC allowed (`PNR_SDC_FILE`, `SIGNOFF_SDC_FILE` in `src/config.json`). It replaces the defaults, so it must define all clocks. |
| Supply | 1.2 V core. Board I/O is 3.3 V. Level shifting, pull-ups and transceivers go on an external Pmod. |
| SRAM | IHP SRAM macros allowed, more than 1, limited only by area. Use `ExtendPowerStripes` for power-pin problems. Magic DRC markers inside macros are acceptable. |
| Analog | Internal analog blocks (for example a PLL) allowed if precheck passes. |
| Reset | Flops do not power up at 0: use `rst_n`. The design loses state when deselected, so the host reloads the program. |
| Required | Reprogrammable after fabrication. Assembler or toolchain, example programs, program loading, verification write-up, architecture and ISA docs, passing GDS/precheck. |
| Protocols | Start: UART, SPI (modes 0–3), I2C (100 and 400 kHz). Stretch: low-speed USB, 10 Mbit Ethernet. For USB and Ethernet, more on-chip work (line coding, CRC, clock recovery) is better. Concurrency and controller/target roles are a plus. |
| Judging | Flexibility (new protocols after fabrication) is the main criterion. Also: protocols shown, unique capabilities, design and verification approach, write-up (heavily weighted: readability and clear explanation of new techniques or flows). No fixed weighting. Fewer protocols with a strong architecture and verification can be competitive. |
| Area scoring | Area is not a judging criterion: smaller designs are allowed, but each winner takes a full 8×4 slot. Area matters only for fitting, timing and routing ("leave room for clock-tree buffers and routing"; run synthesis early). Spend spare area on flexibility and verification aids. |
| Submission | Public, open-source repository (may stay private until submission) with RTL, tests, and a passing GDS and precheck from the Tiny Tapeout flow. Gate-level simulation strongly recommended. Video optional. Submission form comes closer to the deadline. |
| Flow | Stay on the Tiny Tapeout flow. If GitHub Actions hits its 6-hour limit, harden locally and submit with the custom GDS action (latest `ttihp27a` release); precheck must still pass. No extra sign-off beyond flow + precheck. |
| AI tools | Allowed. The write-up must describe how they were used (docs/ai_usage.md). |
| Host interface | Part of the design. The demo board's RP2350 is the natural host; any documented host works. |
| Demo board pins | Every ui_in, uio and uo_out pin is also wired to an RP2350 GPIO; ui_in pins also to DIP switches and the INPUT Pmod. Host software must drive only the host-link pins and leave all other RP2350 GPIOs as inputs, so it never fights a Pmod device or the chip. Keep input switches off (required before firmware 2.0.3). |
| Dates | Deadline January 18, 2027, 11:59 pm AoE. Winners (about 4) announced early February 2027. March 2027 CMOS5L shuttle. |

---

## 2. Architecture

```
            ┌──────────────────────── ASIC ────────────────────────┐
 RP2350 ─SPI┤ Host link (fixed hardware, not a thread)             │
 (host)     │   loads SRAM + config, moves FIFO data, reads status │
            │                                                      │
            │ Barrel core, 60 MHz, 8 thread contexts               │
            │   Instruction SRAM → Fetch → Decode/Regs → Execute → Commit
            │   Slot table (16 slots). Shared: ALU, data SRAM      │
            │                                                      │
            │ Data SRAM: data memory + storage of all FIFOs        │
            │                                                      │
            │ I/O units 0–3 (full)      I/O units 4–7 (lite)       │
            │   TX + RX channels, common blocks; full units also   │
            │   have CRC, stuffing, line coding, DPLL, armed reply │
            │                                                      │
            │ Pin crossbar + ownership                             │
            └──── 8 inputs ──── 8 outputs ──── 8 bidirectional ────┘
```

Principles:
- The I/O units do all bit-level work (timing, framing, coding, CRC). Programs contain only protocol decisions.
- The core takes turns between threads in a fixed order, so a thread cannot change the timing of another thread.
- The host writes all configuration directly into registers. Configuration uses no instruction words.
- Pins are divided between threads, not shared in time.

---

## 3. Key numbers

| Item | Value | Note |
|---|---|---|
| Clock | 60 MHz | 50 MHz oscillator for the RMII option |
| Pin timing | 8.3 ns | Both clock edges (120 MHz effective) |
| Threads | 8 | Hardcaml parameter |
| Slot table | 16 slots | 1 to 4 slots per thread, at least 4 slots apart |
| Instruction rate | Up to 15 M/s per thread | 60 M/s total |
| I/O units | 8: 4 full, 4 lite | Hardcaml parameters |
| Registers | 4 × 16 bits per thread (r0–r3) | Plus 32-bit input and output shift registers |
| Instruction SRAM | 256 × 16 bits (estimate) | Smallest IHP macro that holds the programs |
| Data SRAM | 1 macro (size after synthesis) | Data memory + all FIFO storage; the host sets the split |
| FIFO word | 16 data bits + 2-bit tag | Tags: data, end of message, header, status |
| Host link | 1 lane each way (boot) | Up to 10 Mbps (SCK = clk/6); more lanes later |
| Protocols at the same time | 8 | 1 per thread |

---

## 4. Barrel core

| Feature | Requirement |
|---|---|
| Pipeline | 4 stages: Fetch, Decode/Regs, Execute, Commit. 1 instruction per cycle. |
| Thread context | 8 contexts. Each: PC, 4 registers of 16 bits, 32-bit input shift register (ISR) and output shift register (OSR), link register, flags Z, C, T, A, active config bank. |
| Slot table | 16 slots, written by the host. A thread gets 1 to 4 slots. The slots of 1 thread are at least 4 apart, so there are no hazards, no forwarding and no stalls. A thread without a program has no slots, and its I/O unit is off. |
| Shared blocks | ALU, data SRAM, instruction SRAM. The threads use them in turn, so there is no conflict. |
| Data memory | Part of the data SRAM. MOV reads and writes it with `[r0]`–`[r3]` addresses (the register value is the address). The host sets its size. |
| Program start | Each thread has a start address. Threads can share code (4 UARTs use 1 copy). |
| WAIT | A thread checks its condition only in its own slot (up to 4 cycles late). Edge events are sticky, so no edge is lost. |
| Fetch hold | While a thread waits, the core does not fetch its next instruction again (less SRAM power). |
| Isolation | A thread can change other threads only through FIFOs (with FIFO routing), data memory and event flags. Prove this formally. |

Registers are not data memory. Registers are per-thread flip-flops used by ALU, LDI,
JMP and MOV. Data memory is shared SRAM, reached only by MOV. The compiler spills to
data memory when a program needs more than 4 values.

---

## 5. Instruction set

### 5.1 Formats

All instructions are 16 bits.

| Format | Opcodes | Fields |
|---|---|---|
| I/O | WAIT, IN, OUT, SET | opcode 3 \| bank 1 \| delay or side-set 5 \| operands 7 |
| Compute | MOV, LDI, ALU, JMP | opcode 3 \| bank 1 \| operands 12 |

- **Bank:** selects config bank A or B for this instruction (bit rate, pin mode, sample point changes during a frame).
- **Delay or side-set (I/O format only):** the configuration sets the split, 0 to 3 side-set bits, the rest delay. Side-set changes up to 3 pins in the same cycle as the instruction. Delay adds wait ticks after the instruction.
- MOV is in the compute format because it needs a register, a port and a FIFO tag. It has no delay or side-set field.

Proposed bit positions (keep the real ones in the ISA definition module, and read
them from there in encode, decode and the Hardcaml decoder):

```
Both:     [15:13] opcode   [12] bank
I/O:      [11:7] delay/side-set   [6:0] operands
Compute:  [11:0] operands
```

### 5.2 Opcodes

| Code | Op | Form | Function |
|---|---|---|---|
| 0 | WAIT | `wait <condition>` | Stops the thread until a pin level, pin edge, timer, FIFO condition or event occurs. A timeout (from the configuration) sets flag T. |
| 1 | IN | `in <source>, n` | Moves n bits (1–16) from pins or the RX channel into the ISR. |
| 2 | OUT | `out <destination>, n` | Moves n bits (1–16) from the OSR to pins, pin directions or the TX channel. |
| 3 | SET | `set <destination>, value` | Writes a 5-bit constant to pins, pin directions or event flags. |
| 4 | MOV | `mov rX, <port>` / `mov <port>, rX` | Moves a value between a register and a port. |
| 5 | LDI | `ldi rX.lo\|hi, value` | Loads 8 bits into the low or high byte. 2 instructions load 16 bits. |
| 6 | ALU | `add, sub, and, or, xor, shl, shr, copy` | `rX = rX op rY`; sets Z and C (`copy` sets no flags). A flags-only bit keeps rX (compare). |
| 7 | JMP | `jmp <condition>, label` | Goes to a label. A link condition makes a call; `return` uses the link register. |

### 5.3 Operand encodings

| Field | Encoding |
|---|---|
| WAIT operands (7) | type 3 \| selector 4 |
| WAIT types | 0 pin high, 1 pin low, 2 pin rising, 3 pin falling, 4 timer, 5 FIFO, 6 event, 7 spare |
| WAIT selector | Pin types: index in the thread's pin group (0–15, thread-relative, so code is portable). Timer: delay timer or period tick. FIFO: RX has data, TX has space, host data, end-of-message tag. Event: event flag 0–15 (from other threads or the unit). |
| IN operands (7) | source 3 \| count 4 |
| IN sources | 0 pins, 1 RX channel, 2 nothing |
| OUT operands (7) | destination 3 \| count 4 |
| OUT destinations | 0 pins, 1 pin directions, 2 TX channel, 3 nothing |
| IN/OUT count | Encoded as **count − 1**: codes 0–15 mean 1–16 bits. A count of 0 is useless, so the code space gives 1–16. `out pins, n` drives n pins in parallel; `out tx, n` sends n bits through the TX channel. |
| SET operands (7) | destination 2 \| value 5 |
| SET destinations | 0 pins, 1 pin directions, 2 events |
| MOV operands (12) | direction 1 \| register 2 \| port 5 \| FIFO tag 2 \| spare 2 |
| MOV direction | 0 From_reg (register → port), 1 To_reg (port → register) |
| MOV ports (5) | 0–3 data memory at `[r0]`–`[r3]`, 4 FIFO, 5 ISR, 6 OSR, 7 timer, 8 timestamp, 9 CRC, 10 status, 11 armed reply, 12 event flags, 13–31 spare |
| FIFO tags (2) | 0 data, 1 end of message, 2 header, 3 status |
| LDI operands (12) | register 2 \| byte 1 (0 low, 1 high) \| value 8 \| spare 1 |
| ALU operands (12) | function 3 \| rX 2 \| rY 2 \| dest 1 \| spare 4 |
| ALU functions | 0 add, 1 sub, 2 and, 3 or, 4 xor, 5 shl, 6 shr, 7 copy (`rX = rY`, flags unchanged; the only register-to-register move) |
| ALU dest | 0 write rX and flags, 1 flags only (rX kept) |
| JMP operands (12) | condition 4 \| target 8 (256 words, absolute) |
| JMP conditions | 0 always, 1 call (writes link), 2 return (target from link), 3 Z, 4 not Z, 5 C, 6 not C, 7 T, 8 A, 9 JMP pin high, 10 JMP pin low, 11 r1-- ≠ 0, 12 r2-- ≠ 0, 13 OSR empty, 14 header match, 15 CRC good |
| Registers | 0 r0, 1 r1, 2 r2, 3 r3 |
| Bank | 0 bank A (`Bank0`), 1 bank B (`Bank1`) |
| Flags | Z zero, C carry, T timeout, A arbitration lost (readback differs from driven level) |

### 5.4 ISA definition conventions (OCaml)

- 1 module defines all instruction types. Encode, decode, the reference model, the
  assembler and the Hardcaml decoder all derive from it.
- Each enum has **1 code table** (a list of constructor/code pairs) in the `Encoding`
  module. The same table gives `to_int` (encode) and `of_int` (decode, returns
  `Or_error` for reserved codes).
- A check runs at module load: every constructor has exactly 1 code, codes are
  unique, codes fit the field width. Adding a constructor without a code fails at
  startup.
- `jmp_cond` has 16 constructors, including `Jmp_pin_high` (code 9).
- IN/OUT `count` is stored as `count - 1`.
- Recommended tests:
  - Round trip: `decode (encode i) = i` for random valid instructions.
  - Exhaustive: for all 65,536 words, if `decode w` succeeds then `encode (decode w) = w`.
  - Constrained-random programs against the reference model (RTL differential test).
- Bit positions live in 1 place and the Hardcaml decoder reads them from there.

---

## 6. I/O units

Each thread owns 1 I/O unit. Units 0–3 are **full**, units 4–7 are **lite**. All
units run every cycle, in parallel.

### 6.1 Channel pipelines

```
TX: FIFO → Frame format → CRC* → Stuffing* → Coder → Output timing → pins
RX: pins → Sample + DPLL* → Decoder → Unstuffing* → CRC check* → Frame format → FIFO
(* = full units only. Coder/decoder: line coder in full units; pulse or pin-pair coder in all units.)
```

TX and RX each have their own timer, so 1 thread does full duplex.

### 6.2 Common blocks (all units)

| Block | Function | Configuration | Protocols that need it |
|---|---|---|---|
| FIFOs | TX and RX FIFOs. Words: 16 data bits + 2-bit tag. 2-word flip-flop buffer per channel; storage in the shared data SRAM on a fixed access schedule. Autopull/autopush move whole frames. FIFO routing: TX input from the host link or another thread. | Depth (host sets), TX source, RX destination | All. Deep FIFOs for Ethernet frames, SD blocks, DMX. Routing for bridges. |
| Frame format | Adds/removes start bits, data (1–32, LSB or MSB first), parity, stop bits, ACK slot. | Start, data, parity, stop, ACK, bit order, invert, idle level | UART family, SPI, I2C, SWD, CAN fields, ISO 7816 |
| Lane width | 1, 2 or 4 lanes in all units; 8 lanes in unit 0 only. SDR or DDR. | Lanes, DDR | Dual/quad SPI, SDIO 4-bit, eSPI, Nexus, TDM. Unit 0: octal SPI, eMMC 8-bit |
| Clock mode | Timer (async), drive a clock (CPOL/CPHA), or follow an external clock. | Mode, CPOL, CPHA | SPI modes 0–3, I2C, JTAG, SWD, I2S, PS/2 |
| Timebase | Fractional divider from the clock, or an external clock pin. TX and RX select separately. | Divider, source | All timed protocols. External clock: I2S, TDM, S/PDIF without jitter |
| Output timing | Edges on both clock edges (8.3 ns). | DDR enable | 10BASE-T, CAN FD, WS2812, DShot |
| Sample delay and filter | Samples on both edges. Delay 0 to 128+ cycles with automatic measurement. Filter: off, debounce, majority of 3. | Delay, filter | SPI controller to 30 MHz, CAN FD, SSI, BiSS-C, EnDat |
| Config banks A/B | The instruction bank bit selects the bank. Bank B changes bit rate, pin mode or sample point during a frame. | 2 copies of divider, pin mode, sample point | CAN FD, I3C, SD init, USB end of packet |
| Target mode | Follows an external clock, sends the next bit early, address match, automatic clock stretch, fill value when TX FIFO is empty. | Address, mask, fill value | SPI/I2C/I3C target, SMBus, PS/2 device |
| Pulse coder | Bit or value → pulse width or position; RX measures pulses. | Mode (bit width, value width, position), T0, T1, period | WS2812, DShot, OneShot/MultiShot, servo PWM, PPM, 1-Wire, Joybus, J1850, SENT, PECI, IrDA SIR/FIR |
| Pin-pair coder | 1 symbol drives 2 pins; RX reads 2 pins as 1 symbol. | Complementary, dual-rail, AMI (B8ZS/HDB3), data-strobe | Wiegand, ARINC 429, MIL-STD-1553, T1, E1, G.703, ISDN PRI, SpaceWire, DP AUX, J1850 PWM |
| Gap and break | TX sends a break or idle gap of N bit times. RX finds breaks/gaps and puts an end-of-message tag in the RX FIFO. | N, idle level | LIN, DMX512, RDM, SDI-12, K-Line, Modbus RTU, J1708, BACnet MS/TP, Profibus DP, DH-485, MPI, IO-Link, SBUS, iBUS, DSM, Wiegand |
| Header matcher | 16-bit pattern and mask on bits or frames. Hunt mode drops data until a match. Gives an event and a timestamp. | Pattern, mask, bit/frame mode | HDLC, SDLC, Bisync, DDCMP, Bitbus, X.25, Frame Relay, ISDN, Profibus, M-Bus, NMEA 0183, MAVLink, CRSF, SRXL, S.Port |
| Auto control outputs | Hardware-driven pin roles: TX active (lead/lag), active bank, 1 program flag. | Lead, lag, polarity | RS-485 DE/RE, transceiver enable, split-bidir direction, I3C pull-up, 1-Wire strong pull-up, USB soft connect |
| Edge events and timestamps | Sticky edge events; each edge has a time. | Edge select | Auto-baud, PWM capture, SENT, encoders, start bits |

### 6.3 Full-unit blocks (units 0–3)

| Block | Function | Protocols |
|---|---|---|
| CRC / LFSR | Programmable polynomial up to 32 bits. Start value and final XOR: all zeros or all ones (MOV writes any other start value). 1–4 lanes, 1–4 bits per cycle. TX and RX bits feed it. Parity = 1-bit CRC. | USB CRC5/16, CAN/CAN FD, Ethernet CRC-32, SD (4 × CRC16), HDLC, SMBus PEC |
| Stuffing | Adds/removes 1 bit after N same bits. Settings: N, which values count, stuff bit, fixed stuff bits. | CAN (5), CAN FD (fixed), USB (6 ones), HDLC (5 ones) |
| Line coder/decoder | NRZ, NRZI, Manchester (2 conventions), differential Manchester, BMC, FM0, raw symbols for code violations. | USB, 10BASE-T, MIL-STD-1553, S/PDIF, AES3, DALI, LocalTalk, Token Ring, Profibus PA |
| DPLL clock recovery | Locks the sample point to incoming edges, using both clock edges (6 samples per 10BASE-T half-bit). | USB, 10BASE-T, S/PDIF, ADAT, 1553, SpaceWire |
| Armed response | Sends a preloaded reply when a pattern or good CRC occurs. | Full-speed USB, CAN ACK, ISO 7816 error signal, I3C interrupt |

### 6.4 USB and Ethernet work split

| Work | Low-speed USB | 10BASE-T |
|---|---|---|
| Line levels, pull-up, comparator | External | External |
| Clock recovery | Hardware (DPLL) | Hardware (DPLL, 6 samples per half-bit) |
| Line coding | Hardware (NRZI) | Hardware (Manchester) |
| Bit stuffing | Hardware | Not used |
| Start detection | Hardware (SYNC) | Hardware (preamble, SFD) |
| CRC | Hardware (CRC5, CRC16) | Hardware (CRC-32) |
| Fast reply | Hardware (armed response) | Not used |
| Link pulses | Not used | Program (timer, raw mode) |
| Address check, reset, collisions | Program | Program |
| Enumeration, IP, buffers | Host | Host |

---

## 7. Pins and crossbar

| Control | Function |
|---|---|
| Value | The program sets it each cycle. |
| Output enable | Bidir pins only. The program sets it each cycle. |
| Drive mode | Push-pull, open-drain, open-source, off. |
| Invert | Separate output and input invert. |
| Idle level | Level when the thread stops or resets. |
| Filter | Off, debounce N ticks, majority of 3. |
| Edge events | Rising, falling, both. Sticky until read. |
| Timestamp | Time of each edge. |
| Readback check | Compares driven level with pin level; a difference sets flag A. |
| Owner | 1 thread drives the pin; all threads can read it. Enforced in hardware. |
| Dual-edge I/O | Change and sample on both clock edges (8.3 ns). |
| Split bidir | 1 input + 1 output make 1 bidir signal; optional direction output for a Pmod buffer. |
| Clock-capable inputs | `in[0]` and `in[1]` can clock a shifter directly (host link, SPI target). |

Pin roles per thread: OUT, IN, SET and side-set pin groups (base + count), WAIT/JMP
pin, all through the crossbar. All 24 pins can change on the same cycle.

Example: 8 protocols at the same time (22 of 24 pins).

| Thread | Protocol | In | Out | Bidir |
|---|---|---|---|---|
| 0 | Low-speed USB | 0 | 0 | 2 |
| 1 | I2C controller | 0 | 0 | 2 |
| 2 | I2C target | 0 | 0 | 2 |
| 3 | 1-Wire | 0 | 0 | 1 |
| 4 | SPI controller | 1 | 3 | 0 |
| 5 | SPI target | 3 | 1 | 0 |
| 6 | UART | 1 | 1 | 0 |
| 7 | WS2812 | 0 | 1 | 0 |
| Host link | SPI target (fixed) | 3 | 1 | 0 |
| Used / free | | 8 / 0 | 7 / 1 | 7 / 1 |

---

## 8. Host link

The host link connects the chip to the host (the RP2350). It is fixed hardware, so
it works after reset before any configuration.

Jobs:
- **Load:** after each reset, write programs into the instruction SRAM and the configuration into registers.
- **Operate:** write commands and data into TX FIFOs, read RX FIFOs, read status, start/stop/reset threads.

The protocol pins carry real waveforms. The host link carries only messages. During
a thread-to-thread bridge the host link is idle.

| Item | Value |
|---|---|
| Physical | SPI target, mode 0, 16-bit words, MSB first. `ui_in[0]` SCK, `ui_in[1]` CS_n, `ui_in[2]` MOSI, `uo_out[0]` MISO (3 inputs, 1 output). The pins are sampled by the chip clock through synchronizers: no second clock domain, no asynchronous FIFO, no custom SDC (chosen for area). SCK high and low each at least 3 chip clocks, so SCK ≤ clk/6 (10 MHz at 60 MHz). MISO changes 4 chip clocks after each SCK rising edge. |
| Lanes | Boot: 1 each way, up to 10 Mbps. Expanded (later): more lanes on spare pins chosen by the configuration. |
| Attention pin | Optional spare output; set when a thread has data or an error. |
| Short read | If a FIFO has fewer words than requested, the chip sends only the available words and their count. |

Transfer format (lib/hostlink/header.ml is the definition; the tests and the host library use it):

| Field | Bits | Meaning |
|---|---|---|
| Thread | 3 | Thread 0–7 (selects the FIFO, status or configuration block) |
| Destination | 2 | FIFO, configuration, SRAM, status |
| Read/write | 1 | Burst direction |
| Length | 10 | Number of 16-bit data words |
| Address | 16 | Second word. Start address in configuration or SRAM, auto-incremented (unused for FIFOs) |

- Header layout: thread [15:13], destination [12:11] (0 FIFO, 1 configuration, 2 SRAM, 3 status), read [10], length [9:0].
- Read reply: a count word ([9:0] = data words that follow; fewer than requested is a short read), then the data. MISO is 0 during the header and address words.
- FIFO tags: each group of up to 8 data words has 1 tag word (word k's 2-bit tag at bits [2k+1:2k]); before its group on writes, after it on reads. This needs a 16-bit register on chip instead of a word buffer.
- Configuration is write-only (no read-back mux, for area). SRAM: addresses below 0x8000 are the instruction SRAM; 0x8000 and up the data SRAM (step 9).
- A write to a full TX FIFO drops the word and sets status flag 0; CS_n rising before a write's last word sets flag 1 (status word 1, write 1 to clear). Status word 0 is the chip id `0xE701`.

Status destination: FIFO fill levels and error flags of all threads.

Configuration addressing (lib/config/regmap.ml): addresses 0x0000–0x7FFF are the
thread block, 1 copy per thread, selected by the header's thread number (thread i's
copy also holds I/O unit i's settings), so a config image for 1 protocol instance
works on any thread. Addresses 0x8000–0xFFFF are the chip block (slot table, pins,
data SRAM map, host link); the thread number is ignored there. The initial r0–r3 are
a window: the host writes the thread context directly, so the config block stores no
copy (saves 512 flip-flops).

---

## 9. Messages and bridges

### 9.1 Common message format (all programs)

| Word | Tag | Meaning |
|---|---|---|
| 1 | Header | Command code (write, read, transfer, configure…) |
| 2 | Header | Length (number of data words) |
| 3… | Data | Arguments and payload |
| Last | End of message | Marks the end. A pause, STOP, CS high or frame end makes it automatically. |
| Reply | Status, then data | Status code, then received data words |

Status codes: OK, NACK, CRC error, timeout, arbitration lost, framing or parity
error, overflow.

Each program declares its commands (`command read(addr: 7, count: 8) -> data[count]`).
The assembler generates the program's message parsing and a host library for the
RP2350 (C or MicroPython), for example `i2c_read(0x48, 2)`.

### 9.2 Bridges

- Each standard program is an **adapter**: it accepts and produces messages in the common format.
- A bridge is 2 adapters plus a route. **FIFO routing** connects 1 thread's RX FIFO to another thread's TX FIFO. The core and data memory are also a path.
- The FIFO tags carry message boundaries (UART pause → I2C STOP, SPI CS, CAN frame end).
- Example: UART (thread 6) → I2C (thread 1). A pause on the UART line ends a message; the I2C program sends each message as 1 write to address 0x48 (address from a preloaded register).
- No hardware bridge engine. Reframing is in adapter programs: N adapters cover all pairs.

| Bridge type | User work |
|---|---|
| Byte streams, fixed-address transactions, periodic values | Configuration only |
| Addressed or ID-mapped | Configuration + small mapping table |
| Needs application meaning (Modbus ↔ CANopen, USB classes) | Short mapping program |

---

## 10. Configuration and memory

The assembler makes 2 images:
- **Program image** (16-bit words) → instruction SRAM. All threads share it.
- **Config image** → configuration registers and initial thread registers, written directly by the host.

| Config item | Per | Content |
|---|---|---|
| Slot table | Core | 16 entries: the thread for each slot |
| Thread start | Thread | Start address, initial registers r0–r3 |
| Pin config | Pin | Mode, invert, idle level, filter, edge events, owner, DDR |
| Pin roles | Thread | OUT/IN/SET/side-set pin groups, WAIT/JMP pin, clock-capable input, split-bidir pairs |
| Frame format A and B | I/O unit | Start, data, parity, stop, ACK, lanes, clock mode, divider, sample delay |
| Common block modes | I/O unit | Pulse coder, pin-pair coder, gap and break, header matcher, auto control outputs, target mode |
| Full-unit blocks | Units 0–3 | CRC polynomial, init/xorout bits, lanes; stuffing; line code; DPLL; armed response pattern and reply |
| FIFO routing | I/O unit | TX source, RX destination |
| Data SRAM map | Chip | Depth of each FIFO, size of data memory |
| Host link | Chip | Extra lanes and their pins, attention pin |

Also:
- **Shared code:** instances of the same protocol share 1 copy; only config and preloads differ.
- **Preloaded registers:** the host sets addresses, counts, timeouts.
- **Presets:** `use uart 115200 8N1` expands to all declarations.
- **Overlays:** the host loads rare code (USB enumeration) when needed.
- **Raw mode:** with the frame format off, a program controls each bit, so unusual protocols still work.

Program size estimates (16-bit words): UART 1–2, SPI 1–2, I2C 8–12, SWD ~8, CAN
15–20, low-speed USB 60–100, 10BASE-T 40–60, FlexRay 150–250. The required and
stretch set (UART, SPI, I2C controller + target, USB LS, 10BASE-T) is approximately
130–190 words. Write the USB program early to confirm the SRAM size.

---

## 11. Programming language and assembler

Goals: short programs, readable, self-documenting. 1 source line = 1 instruction,
except `repeat`, `if`, `on`, `send…until`, which expand to fixed, listed sequences.

Assembler checks:
- Every time has a unit or a spec name (no bare numbers).
- Every wait has a timeout or says `forever`.
- No drive on an input pin; open-drain only on bidir pins.
- Timing agrees with the spec min/max table loaded by `spec`.
- All FIFOs and data memory fit the data SRAM.

Outputs: program image, config image, listing (each line with instructions, cycles,
time), timing diagram from the simulator with phase labels, host library.

### 11.1 Declarations (config image, no instructions)

| Declaration | Syntax | Result |
|---|---|---|
| protocol | `protocol <name>` | Program name |
| spec | `spec "<document>"` | Named timing limits (for example `t_HD_STA`) |
| unit, slots | `unit full\|lite, slots 1..4` | Placement, slot entries |
| const | `const NAME = <value><unit>` | Named constant |
| preload | `preload r0..r3 = <value>` | Initial register value |
| pin | `pin NAME = in[i]\|out[i]\|bidir[i] [push_pull\|open_drain\|open_source] [invert] [idle high\|low\|z] [filter ...] [ddr]` | Pin role and config |
| split pin | `pin NAME = split in[i], out[j] [dir out[k]]` | Split-bidir pair |
| clock pin | `pin NAME = in[0\|1] clock` | Clock-capable input |
| bit_rate | `bit_rate <value><unit>` | Timebase divider |
| timebase | `timebase internal \| external <PIN>` | Timebase source |
| frame | `frame start <n> <level>, data <n> lsb\|msb, parity ..., stop <n>, ack read\|drive\|none` (`frame off` = raw mode) | Frame format bank A |
| lanes | `lanes 1\|2\|4\|8 [ddr]` (8: unit 0 only) | Lane width |
| clock | `clock drives <PIN> cpol 0\|1 cpha 0\|1 \| clock follows <PIN> rising\|falling \| clock none` | Clock mode |
| sample | `sample delay <time>\|auto, filter off\|debounce <n>\|majority` | Sample delay, filter |
| bank B | `bank B { ... }` | Config bank B |
| target | `target address <a> mask <m>, stretch auto, fill <value>` | Target mode |
| timeout | `timeout <name> <time> -> <label>` | Timeout and handler |
| pulse | `pulse bit t0 <t> t1 <t> period <t> \| pulse value \| pulse position` | Pulse coder |
| pinpair | `pinpair complementary\|dual_rail\|ami [b8zs\|hdb3]\|data_strobe <PIN>, <PIN>` | Pin-pair coder |
| gap | `gap tx <n> bits, rx <n> bits -> end_message, break rx` | Gap and break |
| header | `header pattern <p> mask <m> [hunt] [bits\|frames]` | Header matcher |
| control | `control <PIN> = tx_active lead <t> lag <t> \| bank \| flag` | Auto control output |
| crc | `crc poly <p> init zeros\|ones xorout zeros\|ones [reflect] lanes <n> bits <n>` | CRC (full units) |
| stuff | `stuff after <n> ones\|zeros\|same insert 0\|1 \| stuff fixed every <n>` | Stuffing (full units) |
| line_code | `line_code nrz\|nrzi\|manchester\|manchester_ieee\|diff_manchester\|bmc\|fm0` | Line coder (full units) |
| dpll | `dpll on` | Clock recovery (full units) |
| arm | `arm reply <words> on match <pattern> \| crc_ok` | Armed response (full units) |
| command | `command <name>(<arg>: <bits>, ...) -> <reply>` | Message format + host library |
| route | `route tx <- host\|thread <n>, route rx -> host\|thread <n>` | FIFO routing |
| adapter | `adapter in <format>, out <format>` | Bridge adapter |
| use | `use <protocol> <params>` | Preset expansion |
| fifo | `fifo tx <n> words, rx <n> words` | FIFO depth in data SRAM |

### 11.2 Statements (instructions)

| Statement | Syntax | Instructions | Notes |
|---|---|---|---|
| label | `<phase_name>:` | none | Every protocol phase has a label |
| wait (pin) | `wait <PIN> high\|low\|rising\|falling` | WAIT pin | Needs timeout or `forever` |
| wait (time) | `wait <time>` | delay field or WAIT timer | Assembler chooses |
| wait (FIFO) | `wait host_data \| wait tx_ready` | WAIT fifo | |
| wait (event) | `wait event <name>` | WAIT event | |
| drive | `drive <PIN> low\|high` | SET pins | Open-drain: high releases |
| release | `release <PIN>` | SET pindirs | |
| side-set | `<stmt> [PIN=0\|1]` | side-set field | Same cycle |
| hold | `<stmt> [hold <time>]` | delay field | Long holds add WAIT timer |
| bank | `<stmt> [bank A\|B]` | bank bit | |
| send bits | `send <n> bits` | OUT pins / OUT tx | |
| send frame | `send frame` | MOV, OUT tx (or autopull: none) | |
| send until | `send frames from host until end_message [, on <flag> -> <label>]` | fixed loop: OUT tx, JMP | Listed |
| receive bits | `receive <n> bits into rX` | IN, MOV | |
| receive frame | `receive frame` | autopush, or IN + MOV | |
| constant | `rX = <value>` | LDI ×1 or ×2 | |
| arithmetic | `rX = rY + rZ` (`- & \| ^ << >>`) | ALU copy + ALU op (1 if rX is rY) | Sets Z, C. If rX is rZ: 1 instruction when the op is commutative, otherwise the compiler uses a free register or spills |
| compare | `compare rX, rY` | ALU sub, flags only | rX and rY kept |
| memory | `rX = [rY] \| [rY] = rX` | MOV mem | |
| if | `if <flag\|PIN> -> <label> \| if ... { } else { }` | JMP | |
| repeat | `repeat <n> { }` | LDI, JMP rX-- | 1 + 1 per pass |
| goto / loop | `goto <label> \| loop { }` | JMP | |
| call / return | `call <name> \| return` | JMP call / return | 1 level |
| on | `on nack\|timeout\|arb_lost\|crc_error\|header -> <label>` | JMP flag | After previous statement |
| signal | `signal <event>` | SET events | |
| report | `report <code> ["text"]` | MOV fifo (status tag) | Text only in listing/library |
| end_message | `end_message` | MOV fifo (end tag) | |
| send header | `send header rX` | MOV fifo (header tag) | |
| crc | `crc reset \| rX = crc` | MOV crc | Full units |
| time | `rX = timestamp <PIN> \| rX = timer` | MOV timestamp / timer | |
| arm reply | `arm reply rX` | MOV armed reply | Full units |
| nop | `nop` | ALU copy r0, r0 (`0xCE00`) | Changes nothing, flags included |

### 11.3 Example: I2C controller write (approximately 12 instructions)

```
protocol i2c_controller  ; Fast-mode, 7-bit, write
spec     "NXP UM10204"   ; loads named timing limits
pin SDA = bidir[0] open_drain
pin SCL = bidir[1] open_drain
bit_rate 400 kHz         ; 1 bit = 2.5 us
frame    data 8 msb, ack read
clock    drives SCL
stretch  SCL, timeout 1 ms -> bus_stuck

idle:
  wait host_data          ; next transaction
start_condition:         ; SDA falls while SCL is high
  drive SDA low  [hold t_HD_STA]
  drive SCL low
address_and_data:        ; address byte, then data
  send frames from host until end_marker,
       on nack -> stop_condition
stop_condition:          ; SDA rises while SCL is high
  drive SDA low
  release SCL    [hold t_SU_STO]
  release SDA
  goto idle
bus_stuck:
  report "SCL low for more than 1 ms"
  goto idle
```

---

## 12. External parts

3.3 V devices connect directly. Standard set: Basic Pmod, Ethernet Pmod,
Low-voltage Pmod. Auto control outputs drive all enable, direction and pull-up
switch pins.

| Part | Set | Protocols |
|---|---|---|
| 2 pull-up resistors | Basic | I2C, SMBus, PMBus, IPMB, DDC, ACCESS.bus, TM1637, Wii extension, CEC |
| USB connector, 1.5 kΩ pull-up on D-, 2 series resistors | Basic | Low-speed USB (soft connect via auto control output) |
| 1-Wire pull-up + strong pull-up FET | Basic | 1-Wire, iButton, Joybus |
| RJ45 with magnetics, TX resistors, RX comparator | Ethernet | 10BASE-T |
| Oscillator on the clock pin | Ethernet | 10BASE-T (±100 ppm), RMII option (50 MHz) |
| Level translators 1.2/1.8 V with direction pins | Low-voltage | PECI, SPMI, RFFE, eSPI, SVID, SVI2, SoundWire, SLIMbus, SD UHS, I3C, MDIO at 1.2 V |
| 5 V level shifter (open-drain safe) | Simple | PS/2, AT, ADB, Commodore IEC, Atari SIO, Game Boy, Genesis, NES/SNES, debugWIRE, BDM |
| RS-485/RS-422 transceiver | Off the shelf | RS-485/422, Modbus, DMX, RDM, Profibus DP, BACnet, DH-485, P-NET, Interbus, CC-Link, OSDP, J1708, MPI, Bitbus, SSI, BiSS-C, EnDat, Tamagawa, Panasonic, Yaskawa, NMEA 0183, ARCNET, LocalTalk, GeoPort |
| RS-232 transceiver | Off the shelf | RS-232, RS-423 |
| CAN transceiver (no CAN controller) | Off the shelf | CAN, CAN FD, CAN XL, DeviceNet, CANopen, J1939, NMEA 2000, ARINC 825 |
| LIN / K-Line transceiver | Off the shelf | LIN, K-Line |
| Automotive transceivers | Off the shelf | FlexRay, PSI5, DSI3, J1850 |
| USB full-speed transceiver | Off the shelf | Full-speed USB |
| Ethernet PHY (RMII) | Off the shelf | 100BASE-TX, 100BASE-T1, 10BASE-T1S, AFDX, Sercos III, EtherCAT master, PROFINET |
| LVDS/differential transceiver | Off the shelf | SpaceWire, DisplayPort AUX |
| Aerospace transceivers | Off the shelf | MIL-STD-1553, ARINC 429, ARINC 629 |
| Line interface unit | Off the shelf | T1, E1, G.703, ISDN, ATM on T1/E1 |
| Protocol modem/interface IC | Off the shelf | HART, KNX TP, M-Bus, AS-i, Profibus PA, FF H1, IO-Link, X10, ControlNet, Token Ring 4 Mbps |
| IR transceiver | Off the shelf | IrDA SIR/FIR |
| Optical module | Off the shelf | ADAT, optical S/PDIF |
| Audio transformer | Simple | AES3 |
| Optocoupler + transistor | Simple | MIDI, DALI |
| Open-collector transistor | Simple | SeaTalk |
| VPP switch (9–13 V) | Simple | ICSP |
| Card socket | Simple | ISO 7816 |
| Reader module | Off the shelf | Magnetic stripe |
| Direction buffer (split bidir) | Simple | eMMC 8-bit, octal SPI with other bidir protocols |

---

## 13. Protocol support summary

- **Supported on-chip:** UART/USART, SPI (single/dual/quad/octal ≤30 MHz), Microwire, I2C, SMBus, PMBus, AVSBus, IPMB, 1-Wire, SD/SDIO 1/4-bit, MMC/eMMC, Memory Stick, SGPIO, MDIO, TM1637, WS2812, APA102, JTAG, cJTAG, SWD, SWO, Nexus, BDM, debugWIRE, PDI, UPDI, TPI, Spy-Bi-Wire, C2, I2S, TDM, PDM, S/PDIF ≤96 kHz, low-speed USB, PS/2, AT, ADB, ACCESS.bus, Commodore IEC, Atari SIO, DDC, CEC, HDLC family (HDLC, SDLC, Bisync, DDCMP, PPP, SLIP, X.25, Frame Relay), SDI-12, Wiegand, iButton, TTP, all hobby/RC protocols, all game-console protocols.
- **Supported with a simple external part:** see section 12 (RS-232/422/485 family, CAN family, LIN, FlexRay, automotive and industrial buses, full-speed USB, 10BASE-T, 100BASE-TX via RMII PHY, low-voltage protocols, aerospace buses, T1/E1, audio over AES3/ADAT/MIDI).
- **Not possible:** multi-Gbps and high-speed differential links (USB HS/3.x/4, PCIe and other interconnects, SATA/SAS, HDMI/DP main link, MIPI PHYs, UFS, JESD204, LVDS display links, Ethernet ≥1 Gbps direct), S/PDIF 192 kHz, MADI, AES50, Token Ring 16 Mbps, AMD SVI3, MOST, A2B, LonWorks, Insteon, Hiperface (analog part), Hiperface DSL, DSL.

---

## 14. Limits

| Limit | Value | Reason |
|---|---|---|
| Fastest pin edge | 8.3 ns | Both edges of 60 MHz |
| SPI controller | 30 MHz | SCLK = clk/2; sample delay compensates the 10 ns round trip |
| SPI target / external clocks | ~10 MHz if oversampled like the host link | Clock-capable inputs would allow more; STA must confirm |
| Instruction rate | 15 M/s per thread, 60 M/s total | 1 core at 60 MHz |
| Concurrent protocols | 8 | Thread/unit parameters |
| With CRC/stuffing/line coding | 4 at once | 4 full units |
| Registers | 4 per thread | Compiler spills |
| Instruction SRAM | 256 words (estimate) | Small by choice; higher layers on the host |
| Data SRAM | Not known | Synthesis decides |
| Host link | 10 Mbps each way (boot, 1 lane) | Sampled by the chip clock |
| Signals | Digital, 3.3 V at the board | No analog pads |
| 10BASE-T clock recovery | 6 samples per half-bit | Simulate early |
| Area | Not known | Synthesis and place-and-route must confirm |

Trade-off versus RP2040 PIO: a PIO state machine runs 1 instruction per cycle; a
thread here gets 1 slot in 4. For supported protocols the I/O units remove the need
for fast software loops; for an unusual raw-mode protocol, PIO software can react faster.

---

## 15. Design decisions

| Decision | Alternatives | PPA | Flexibility | Ease of use |
|---|---|---|---|---|
| Barrel core, 8 threads, fixed slot table | 8 PIO-style engines; fast CPU + interrupts | 1 fetch/decode/ALU for 8 threads; no hazard logic | 8 protocols at once; provable isolation | Simple sequential programs |
| 4 full + 4 lite units | 8 full; shared engine pool | Full blocks only where needed | 4 coded protocols at once | `unit full\|lite`, checked |
| Bit-level work in I/O units | Software bit timing | Smaller SRAM, lower instruction rate | Higher speeds | Programs = decisions only |
| Host-written configuration | Setup code | No SRAM words for setup | Per-instance settings | Declarations, presets |
| 4 registers per thread | 8 | Saves ~512 flip-flops | Preloads + I/O units cover it | Compiler spills |
| FIFO storage in shared data SRAM | Flip-flop FIFOs | Denser storage | Host-set depths, whole frames fit | Fewer overflows |
| CRC init/xorout as 1 bit each | 32-bit registers | Saves ~250 flip-flops | MOV writes other values | Fewer settings |
| 8 lanes in unit 0 only | All units | Smaller shift paths | Octal SPI uses all bidir pins anyway | — |
| Crossbar | Fixed pin windows | ~48 eight-way muxes | 8 protocols on 24 pins | Named pins |
| Dual-edge I/O, clock-capable inputs | PLL | 1 falling-edge flop per pin, no analog risk | 120 MHz effective sampling | Invisible |
| SPI host link with extra lanes | UART link; parallel bus | 4 fixed pins | 30–120 Mbps | Standard SPI |
| Thread enable, fetch hold | Always on | Less switching | — | — |
| Spec-checked language, presets, host libraries | Plain assembler | No area | Commands, adapters, bridges | Short, self-documenting |

---

## 16. Area budget (estimates; fill "measured" after synthesis)

| Block | Main storage (estimate) | Measured cells |
|---|---|---|
| Thread contexts (8) | ~1,200 flip-flops | |
| Core pipeline, ALU, slot table | ~200 flip-flops + logic | |
| Instruction SRAM | 1 macro (256 × 16) | |
| Data SRAM | 1 macro | |
| FIFO buffers | 576 flip-flops (8 × 2 × 2 × 18) | |
| Common blocks (8 units) | config + counters | |
| Full-unit blocks (4 units) | ~100 flip-flops each + logic | |
| Pin configuration (24) | ~290 flip-flops | |
| Crossbar | logic only | |
| Host link | ~170 flip-flops (SPI shifters 43, transfer controller ~125) | |

For the write-up: synthesize variants (threads, full/lite counts, registers, FIFO
depth) and report area per block, protocols per 1,000 cells, maximum frequency after
place-and-route, and program size per protocol versus a PIO-style version.

---

## 17. RTL roadmap

Each step uses the steps before it. After each step the design must pass simulation
and the GDS flow. The reference model (step 1) is the golden reference. Write the
assembler during steps 4–7.

| Step | Premise | Focus | Week |
|---|---|---|---|
| 0. Flow and skeleton | TT IHP template, Hardcaml→Verilog, simulation, GDS flow, 1 SRAM macro | Precheck passes; SRAM power stripes; `rst_n`; parameters | 1 (Dec 18–24) |
| 1. ISA definition | 1 OCaml definition → RTL decoder, assembler encoder, reference model | Code tables both ways; round-trip and exhaustive tests | 1 |
| 2. Host link (1 lane) | SPI target on `ui_in[0..2]`/`uo_out[0]`, sampled by the chip clock; header, bursts, status, short reads | Boot works with no config; no second clock domain | 1 |
| 3. Configuration registers | Register map from 1 OCaml map | Same map for RTL and assembler; reset values; small widths | 1 |
| 4. Core, 1 thread | SRAM wrapper, pipeline, 4 regs, ALU, LDI, MOV, JMP, call/return | Differential tests vs model; SRAM latency | 2 (Dec 25–31) |
| 5. Core, 8 threads | Contexts, slot table, spacing, thread enable, fetch hold | Formal isolation proof | 2 |
| 6. Pins and crossbar | Pin config, ownership, dual-edge, split bidir, clock inputs | 1 driver per pin (formal); synchronizer latency; falling-edge STA | 2 |
| 7. Lite I/O unit | TX/RX channels, 2-word FIFOs, frame format, clock modes, timebase, sample delay; WAIT/IN/OUT/SET/side-set/delay | Exact timing vs protocol models. **Milestone A (Jan 7): 2 threads + 2 lite units, UART/SPI/I2C, precheck passes** | 3 (Jan 1–7) |
| 8. Common blocks 1 | Target mode, banks, auto control outputs, gap/break, header matcher | Address match, clock stretch, TX-active lead/lag | 3 |
| 9. Data SRAM and FIFOs | Fixed access schedule, tags, routing, depths | Known timing; backpressure; tags travel with data | 4 (Jan 8–14) |
| 10. Common blocks 2 | Pulse coder, pin-pair coder, lane width | 8.3 ns pulse widths; shift path speed | 4 |
| 11. Full-unit blocks | CRC, stuffing, line coder, DPLL, armed response | CRC test vectors; DPLL with offset/jitter; reply timing | 4 |
| 12. Low-speed USB | USB program + full-unit setup; descriptors on host | Turnaround, SE0/EOP; host model, then PC via FPGA. **Milestone B (Jan 14)** | 4 |
| 13. 10BASE-T (if time) | Manchester TX, DPLL RX, link pulses, CRC-32 | 6 samples per half-bit with ±100 ppm | 5 (Jan 15–18) |
| 14. Scale and close | Parameter variants, area budget, timing at 60 MHz, gate-level sim | Largest variant that fits; clean precheck | 5 |
| 15. Final verification and submission | Formal proofs, coverage, GL tests, final GDS, repo, write-up | Clear write-up of verification and techniques | 5 |

If time is short, submit Milestone A plus completed steps.

---

## 18. Open decisions

| Item | Status | Note |
|---|---|---|
| PLL above 120 MHz effective | Optional | Not needed for the current protocol list; tapeout risk |
| Host link clocking | Done | Sampled by the chip clock (SCK ≤ clk/6). Driving data synchronously with the RP2350-generated clock (2× speed, needs phase alignment) remains a later option |
| 100BASE-TX via RMII PHY | Option | 50 MHz oscillator; full units move 2 bits/cycle; host link limits sustained traffic |
| Host link header format | Done | Section 8; lib/hostlink/header.ml |
| Data SRAM size | After synthesis | Sets maximum FIFO depth and data memory |
| Bit positions of operand fields | Done | `Spec.Encoding.Layout` in lib/isa/spec.ml; fields high to low in the order of section 5.3 |
| Reference model semantics not fixed here | Defaults in lib/isa/model.ml | ALU carry (sub = no borrow; shifts by `ry land 15`), `r1--`/`r2--` (decrement, then test), data memory address past the end (read 0, write dropped), shift directions, when delay/side-set/bank apply, WAIT timeout and flag T, flag A, illegal words. Listed at the top of model.ml; change model and RTL together |
| Config register storage | Clock-gated flip-flops | The map stores 1,161 bits in 124 words. Each word has 1 IHP integrated clock gate (sg13cmos5l_lgcp_1) and asynchronously reset flip-flops with the write data on D, so there is no enable mux per bit and no short Q-to-D loop for hold repair to pad. Latches would be smaller again but make timing analysis and the gate-level tests harder; revisit only if the design stops fitting. Largest users: thread pin groups 304, FIFO map 208, frame format 208 |
| Config read-back | None (for area) | A read mux over 1,161 bits costs about a fifth of the registers. Bring-up and tests check configuration through its effects (the parity bit until step 4, then the core and pins). Add one only if silicon bring-up proves it necessary |
| Data memory size | Step 9 | `Params.data_mem_words` (0 allowed). Placeholder 64 until real programs measure spill |
| `nop`, `rX = rY + rZ`, `compare` | Done | ALU function 7 = copy (register-to-register move), ALU dest bit = flags only. Sections 5.2, 5.3, 11.2 |
