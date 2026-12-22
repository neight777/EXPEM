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

    {2 What is here now (roadmap steps 0-3)}

    - Host link (step 2) on ui_in[0] = SCK, ui_in[1] = CS_n, ui_in[2] = MOSI and
      uo_out[0] = MISO (lib/hostlink/header.ml defines the transfer format).
    - Configuration registers (step 3), written by the host link.
    - Instruction SRAM (IHP 256x16 macro, instance "sram"), written and read back by
      the host link. The core (step 4) will share it.
    - uio_out[7] = parity of all configuration registers, with uio_oe[7] = 0, so it
      never reaches the pin. Nothing reads the configuration until steps 4-7, and
      Hardcaml drops logic that reaches no output; this keeps the registers in the
      netlist so the GDS flow measures them, and lets the pin tests see config writes.
      Remove it once the core and I/O units use the registers. *)

open! Core
open Hardcaml
open Signal

let create (scope : Scope.t) (i : _ Tt.Pins.I.t) : _ Tt.Pins.O.t =
  (* One register spec for the whole design: clocked by clk, synchronously cleared
     while rst_n is low. *)
  let clear = ~:(i.rst_n) in
  let spec = Reg_spec.create ~clock:i.clk ~clear () in
  let imem_rdata = wire 16 in
  let host =
    Hostlink.Top.create
      scope
      { clock = i.clk
      ; clear
      ; sck = i.ui_in.:(0)
      ; cs_n = i.ui_in.:(1)
      ; mosi = i.ui_in.:(2)
      ; rx_available = zero 10 (* FIFOs: roadmap steps 7 and 9 *)
      ; rx_data = zero 16
      ; rx_tag = zero 2
      ; tx_full = gnd
      ; imem_rdata
      ; status_extra = zero 16
      }
  in
  let b = host.burst in
  let imem =
    Ihp.Sram.Sram_256x16.create
      ~instance:"sram"
      { clock = i.clk
      ; men = b.imem_men
      ; wen = b.imem_wen
      ; ren = b.imem_ren
      ; addr = b.imem_addr
      ; din = b.imem_din
      ; bm = ones 16
      }
  in
  imem_rdata <== imem.dout;
  let config =
    Config.Registers.create
      spec
      { enable = b.cfg_enable
      ; thread = b.cfg_thread
      ; address = b.cfg_address
      ; data = b.cfg_data
      }
  in
  let config_parity =
    Hashtbl.to_alist config.words
    |> List.sort ~compare:(fun (a, _) (b, _) -> Poly.compare a b)
    |> List.concat_map ~f:(fun (_, word) -> bits_lsb word)
    |> reduce ~f:( ^: )
  in
  { uo_out = zero 7 @: host.miso
  ; uio_out = config_parity @: zero 7
  ; uio_oe = zero 8
  }
;;
