(** Helpers for the TT pins.

    Signals arriving on [ui_in] / [uio_in] come from outside the chip and change at any
    time, not in step with [clk]. Pass them through {!synchronize} before any logic
    uses them, otherwise a flip-flop can sample a value mid-transition (metastability)
    or different bits of a bus can be caught on different cycles. *)

open! Core
open Hardcaml
open Signal

(** [synchronize spec s] is [s] delayed by [stages] (default 2) flip-flops. Use it on
    every external input; it adds [stages] cycles of latency. *)
let synchronize ?(stages = 2) spec s = pipeline spec ~n:stages s

(** Output-enable for the bidirectional pins from a list of output bit numbers, e.g.
    [oe_of_bits [0; 1; 2; 3]] makes uio[3:0] outputs and uio[7:4] inputs. *)
let oe_of_bits bits =
  List.fold bits ~init:0 ~f:(fun acc b ->
    if b < 0 || b > 7 then raise_s [%message "Tt.Io.oe_of_bits: bit out of range" (b : int)];
    acc lor (1 lsl b))
  |> of_int ~width:8
;;
