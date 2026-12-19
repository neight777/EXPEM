(** IHP single-port SRAM macros ([RM_IHPSG13_1P_<words>x<width>_c2_bm_bist]).

    In the Verilog this is an instance of the PDK macro, placed and powered by the
    settings in src/config.json (MACROS, PDN_MACRO_CONNECTIONS). In Cyclesim it is a
    Hardcaml model with the same timing, since Cyclesim cannot simulate a black box
    (see {!Tt.Target}). cocotb uses IHP's own behavioural model from test/sram_model.

    {[
      module Sram = Ihp.Sram.Make (struct let words = 256 let width = 16 end)
      let o = Sram.create ~instance:"sram" { clock; men; wen; ren; addr; din; bm }
    ]}

    Rules (from TinyTapeout/ttihp-cmos5l-sram-example):
    - Instantiate it in the top module and use the same [~instance] name as in
      src/config.json. Inside a sub-module the flattened name is
      ["<submodule instance>.<instance>"].
    - Drive every input from a register.
    - Behaviour: on a rising clock edge with [men] high, [wen] writes [din] to [addr]
      (only the bits set in [bm]), and [ren] reads [addr] into [dout]. [dout] holds its
      value otherwise.
    - Each macro size needs its own MACROS entry, src/sram_bb.v black box and
      test/sram_model wrapper (all from the PDK), and a tile size that fits it. *)

open! Core
open Hardcaml
open Signal

module type Config = sig
  val words : int
  val width : int
end

module Make (Config : Config) = struct
  let addr_bits = Int.ceil_log2 Config.words

  let () =
    if not (Int.is_pow2 Config.words)
    then raise_s [%message "Ihp.Sram: words must be a power of two" (Config.words : int)]
  ;;

  let macro_name = [%string "RM_IHPSG13_1P_%{Config.words#Int}x%{Config.width#Int}_c2_bm_bist"]

  module I = struct
    type 'a t =
      { clock : 'a
      ; men : 'a (** Memory enable: the macro ignores everything else while low. *)
      ; wen : 'a (** Write. *)
      ; ren : 'a (** Read. *)
      ; addr : 'a [@bits addr_bits]
      ; din : 'a [@bits Config.width]
      ; bm : 'a [@bits Config.width] (** Bit mask: a write changes only bits set here. *)
      }
    [@@deriving hardcaml]
  end

  module O = struct
    type 'a t = { dout : 'a [@bits Config.width] } [@@deriving hardcaml]
  end

  let macro ~instance (i : _ I.t) : _ O.t =
    let o =
      Instantiation.create
        ()
        ~name:macro_name
        ~instance
        ~inputs:
          [ "A_CLK", i.clock
          ; "A_MEN", i.men
          ; "A_WEN", i.wen
          ; "A_REN", i.ren
          ; "A_ADDR", i.addr
          ; "A_DIN", i.din
          ; "A_DLY", vdd (* must be tied high (macro datasheet) *)
          ; "A_BM", i.bm
          ; "A_BIST_CLK", gnd (* BIST port unused *)
          ; "A_BIST_EN", gnd
          ; "A_BIST_MEN", gnd
          ; "A_BIST_WEN", gnd
          ; "A_BIST_REN", gnd
          ; "A_BIST_ADDR", zero addr_bits
          ; "A_BIST_DIN", zero Config.width
          ; "A_BIST_BM", zero Config.width
          ]
        ~outputs:[ "A_DOUT", Config.width ]
    in
    { dout = Map.find_exn o "A_DOUT" }
  ;;

  (* One [words x 1] RAM per bit, so the bit mask needs no read-modify-write. *)
  let model (i : _ I.t) : _ O.t =
    let bit b =
      (Ram.create
         ~collision_mode:Read_before_write
         ~size:Config.words
         ~write_ports:
           [| { write_clock = i.clock
              ; write_address = i.addr
              ; write_enable = i.men &: i.wen &: i.bm.:(b)
              ; write_data = i.din.:(b)
              }
           |]
         ~read_ports:
           [| { read_clock = i.clock; read_address = i.addr; read_enable = i.men &: i.ren }
           |]
         ()).(0)
    in
    { dout = concat_lsb (List.init Config.width ~f:bit) }
  ;;

  let create ~instance (i : _ I.t) : _ O.t =
    if Tt.Target.is_simulation () then model i else macro ~instance i
  ;;

  (** A do-nothing SRAM that keeps the macro in the design while you have no real use
      for it (src/config.json places and powers instance [instance], and LibreLane fails
      if it is missing).

      After reset it writes 0 to word 0 once, then reads word 0 on every cycle, so its
      output is always defined (IHP's simulation model returns X for unwritten words).
      The result is a 1-bit signal that is always 0. Connect it to an output bit that is
      never driven, e.g. a [uio_out] bit whose [uio_oe] bit is 0: Hardcaml only emits
      logic that reaches an output, so an unconnected SRAM would vanish from the Verilog. *)
  let placeholder ~instance (spec : Reg_spec.t) =
    let clock = Reg_spec.clock spec in
    let enabled = reg spec vdd (* 0 in reset, 1 from the first edge after *) in
    let written = reg spec enabled (* one cycle later: the write has happened *) in
    let o =
      create
        ~instance
        { clock
        ; men = enabled
        ; wen = enabled &: ~:written
        ; ren = written
        ; addr = zero addr_bits
        ; din = zero Config.width
        ; bm = ones Config.width
        }
    in
    reduce ~f:( |: ) (bits_lsb o.dout) &: written
  ;;
end

module Sram_256x16 = Make (struct
    let words = 256
    let width = 16
  end)
