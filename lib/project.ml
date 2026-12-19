(** The Tiny Tapeout design: everything between the TT pins.

    [make verilog] renders this, and every sub-module it instantiates, to
    src/<top_module>.v. This is the chip's top level: each block below has its
    own folder under lib/ with a top.ml that wires the folder together, and
    this function instantiates those tops (docs/project_layout.md has the map).

    {2 Where the blocks of the plan go (board section 1)}

    - [Hostlink.Top]: SPI host link on ui_in[0..] (roadmap step 2).
    - [Config.Registers]: written by the host link, read by every block (step 3).
    - [Barrel.Top]: the 8-thread core and its instruction SRAM (steps 4-5).
    - [Crossbar.Top]: owns uo_out / uio_out / uio_oe (step 6).
    - [Iounit.Top], one per unit, full or lite from [Params] (steps 7-11).
    - [Dmem.Top]: the data SRAM shared by data memory and FIFOs (step 9).

    The plan uses 2 SRAM macros (instruction and data). src/config.json places
    1 (instance "sram"); the second needs its own entry under MACROS and
    PDN_MACRO_CONNECTIONS, with an instance name that matches the Hardcaml one.

    {2 The pins}

    Inputs, in [i : Signal.t Tt.Pins.I.t]:
    - [i.clk]: the clock (60 MHz target; see CLOCK_PERIOD in src/config.json).
    - [i.rst_n]: reset, active LOW. Flip-flops do not power up at 0 on silicon, so
      everything that needs a known value must be cleared by reset.
    - [i.ena]: high whenever the design is selected and powered; usually ignored.
    - [i.ui_in]: 8 dedicated inputs.
    - [i.uio_in]: what is on the 8 bidirectional pins (for bits you are not driving).

    Outputs, the record you return:
    - [uo_out]: 8 dedicated outputs.
    - [uio_out]: values to drive on the bidirectional pins...
    - [uio_oe]: ...for each bit set to 1 here. A 0 bit makes that pin an input,
      read through [i.uio_in]. Bits of [uio_oe] can change at run time
      (e.g. an I2C SDA line switching between driving and listening).

    Working with buses: [s.:(3)] is bit 3, [s.:[7, 4]] is bits 7 down to 4,
    [a @: b] concatenates (a in the high bits), [of_int ~width:8 0x0F] is a constant.

    {2 This example}

    A placeholder that exercises every pin; replace it with your design.
    - [uo_out] = [ui_in], or [ui_in] inverted while [uio[4]] is high
      (two-cycle latency from the input synchronisers).
    - [uio[3:0]] are outputs: a free-running 4-bit counter, cleared by reset.
    - [uio[7:4]] are inputs; only [uio[4]] is used.
    - A placeholder IHP SRAM (instance "sram", see src/config.json) is kept in the
      design; it does nothing visible. Replace it when you use the SRAM for real. *)

open! Core
open Hardcaml
open Signal

let create (_scope : Scope.t) (i : _ Tt.Pins.I.t) : _ Tt.Pins.O.t =
  (* One register spec for the whole design: clocked by clk, synchronously cleared
     while rst_n is low. *)
  let spec = Reg_spec.create ~clock:i.clk ~clear:~:(i.rst_n) () in
  (* External inputs: synchronise before use. *)
  let ui = Tt.Io.synchronize spec i.ui_in in
  let uio_in = Tt.Io.synchronize spec i.uio_in in
  let invert = uio_in.:(4) in
  (* Dedicated outputs, registered so they change cleanly on a clock edge. *)
  let uo_out = reg spec (mux2 invert ~:ui ui) in
  (* Bidirectional pins: uio[3:0] driven by a counter, uio[7:4] left as inputs. *)
  let counter = reg_fb spec ~width:4 ~f:(fun c -> c +:. 1) in
  (* Placeholder SRAM: keeps the macro that src/config.json places (instance "sram")
     in the design. Its always-0 result goes to uio_out[7], which is never driven
     because uio_oe[7] = 0, so it changes nothing on the pins. *)
  let sram_keepalive = Ihp.Sram.Sram_256x16.placeholder ~instance:"sram" spec in
  { uo_out
  ; uio_out = sram_keepalive @: zero 3 @: counter
  ; uio_oe = Tt.Io.oe_of_bits [ 0; 1; 2; 3 ]
  }
;;
