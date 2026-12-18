(** The Tiny Tapeout design: everything between the TT pins.

    [make verilog] renders this, and every sub-module it instantiates, to
    src/<top_module>.v. Put reusable blocks in their own files under lib/ and
    instantiate them here (README.md, "Growing the design").

    Current design: a minimal interface to the IHP 256x16 SRAM macro, ported from
    TinyTapeout/ttihp-cmos5l-sram-example. One command per clock cycle, sampled on the
    rising edge of clk:
    - [ui_in[7:6] = 00]: read: the SRAM reads the word at the address register;
    - [01]: address register <= [uio_in];
    - [10]: write the low byte of the addressed word with [uio_in];
    - [11]: write the high byte;
    - [ui_in[0]] selects the byte on [uo_out] (0: low, 1: high).

    Inputs are registered, so a command reaches the SRAM one edge after it is sampled.
    [uo_out] shows the last word the SRAM read; writes do not change it. After a set
    address command, the word is on [uo_out] after the third rising edge, counting the
    one that samples the command. *)

open! Core
open Hardcaml
open Signal
module Sram = Ihp.Sram.Sram_256x16

(* Must match MACROS and PDN_MACRO_CONNECTIONS in src/config.json. *)
let sram_instance = "sram"

let create (_scope : Scope.t) (i : _ Tt.Pins.I.t) : _ Tt.Pins.O.t =
  let spec = Reg_spec.create ~clock:i.clk () in
  (* Register the inputs, so that every SRAM input comes from a flip-flop. *)
  let men_q = reg spec i.rst_n in
  let cmd_q = reg spec (mux2 i.rst_n i.ui_in.:[7, 6] (zero 2)) in
  let data_q = reg spec i.uio_in in
  let addr =
    reg
      (Reg_spec.override spec ~clear:~:(i.rst_n))
      ~enable:(cmd_q ==:. 0b01)
      data_q
  in
  let write = cmd_q.:(1) in
  let sram =
    Sram.create
      ~instance:sram_instance
      { clock = i.clk
      ; men = men_q
      ; wen = write
      ; ren = ~:write
      ; addr
      ; din = data_q @: data_q
      ; bm = mux2 cmd_q.:(0) (of_int ~width:16 0xFF00) (of_int ~width:16 0x00FF)
      }
  in
  { uo_out = mux2 i.ui_in.:(0) sram.dout.:[15, 8] sram.dout.:[7, 0]
  ; uio_out = zero 8
  ; uio_oe = zero 8
  }
;;
