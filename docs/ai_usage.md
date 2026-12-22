# AI usage

The competition allows AI tools and asks entrants to describe how they used them.
This file records that use as the project goes. Each entry says what the AI did, what
a person decided, and how the result was checked.

Tool: Claude (Anthropic), used through Claude Code in the project repository and
through claude.ai for the design discussions behind `docs/design.md`.

## How the work is split

- **Decisions are made by a person.** The architecture, the trade-offs and the open
  questions in `docs/design.md` (section 18) are decided by the author. Where the AI
  chose a default (for example ALU carry rules), the default is listed as an open
  decision until the author confirms it.
- **The AI writes code and analysis on request.** Every piece of generated RTL or
  model code comes with tests in `test/hardcaml/`, and those tests, not review alone,
  are what the code is accepted on.
- **Numbers come from sources, not memory.** Area figures were read from the IHP PDK
  files (SRAM macro LEFs, standard-cell LEFs, IO pad liberty files). Competition and
  Tiny Tapeout rules were read from the published pages.

## Log

### 2026-12-20: ISA definition and configuration registers (roadmap steps 1 and 3)

- **ISA (step 1).** The AI checked `lib/isa/spec.ml` against design.md, found a missing
  JMP condition code and an integer MOV port field, and proposed the fixes. It wrote
  the bit layout with a load-time check that each format covers 16 bits, the software
  encoder and decoder, the Hardcaml decoder and the reference model.
  - Checked by: a round trip on 100,000 random instructions, all 65,536 words decoded
    and re-encoded, and the RTL decoder compared with the software decoder on every
    word. Model behaviour is pinned by expect tests that run short programs.
- **ISA gap found by review.** The AI pointed out that `nop` (`MOV r0, r0`),
  `rX = rY + rZ` and `compare` could not work with the encoding as documented. The
  author chose the fix: ALU function 7 = copy, and a flags-only ALU bit.
- **Area analysis.** On request, the AI compared data memory in SRAM with more registers
  and other options, using macro and cell sizes from the PDK. The author decided to
  keep data memory as a parameter and size it once real programs exist.
- **Configuration registers (step 3).** The AI wrote the register map, the config image
  builder and the register RTL. It proposed storing no copy of the initial thread
  registers (a write window instead), which saves 512 flip-flops.
  - Checked by: a random value written into every field through the host-link write
    port and read back, plus tests for thread isolation, unmapped addresses and the
    write window.
- **Tooling fix.** The AI found that expect tests in test sub-folders could not save
  corrected output (a dune `include_subdirs` issue) and gave each sub-folder its own
  test library.
- **Rules check.** The AI compared design.md with the Tiny Tapeout specs, the demo board
  documentation and the competition pages, and added the missing rules to design.md
  section 1.
- **Host link (step 2).** The author kept minimum area as the goal. Following that, the
  AI designed the host link to sample SPI with the chip clock instead of using a second
  clock domain, then wrote the transfer format, the RTL, a software SPI host and the
  tests. It also merged registers that held the same value, which cut about 56
  flip-flops.
  - Checked by: Cyclesim tests with models of the SRAM, FIFOs and configuration port
    (status, burst writes and reads, short reads, FIFO tags, overflow and abort flags),
    whole-chip tests through the Tiny Tapeout pins, and cocotb tests on the generated
    Verilog with IHP's SRAM model.
- **Configuration registers (step 3) and sign-off.** The AI built the register map and
  the register RTL, and ran the Tiny Tapeout flow. From the GDS report it found that
  most of the remaining area came from the per-bit write-enable muxes of the 1,161
  configuration flip-flops and about 1,400 hold-fix delay cells on their feedback
  loops. To cut that area, it replaced the muxes with 1 IHP clock-gate cell per
  register word and asynchronously reset flip-flops, keeping a single-clock model for
  simulation.
  - Checked by: an expect test showing the silicon build has 124 clock gates and no
    enable logic on any gated flip-flop; Cyclesim and cocotb tests; GDS with timing,
    DRC and LVS; the Tiny Tapeout precheck; and gate-level simulation of the netlist.
