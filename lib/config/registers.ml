(* Configuration registers (RTL).
   Plan: board 9, roadmap step 3.

   Built from Regmap: 1 register per stored word (per thread for the thread block),
   holding only the bits its fields use, cleared to the fields' reset values. The host
   link drives [Write]; every block reads its fields with [get]. A [Window] register
   has no storage here: its owner (for example the core, for the initial r0-r3) uses
   [window_write] as a write strobe and takes the value from the write data.

   Area: on silicon ([Tt.Target.Synthesis]) each stored word gets 1 integrated clock
   gate (IHP sg13cmos5l_lgcp_1) opened by its write strobe, and its flip-flops take the
   write data straight on D. The usual alternative, an enable mux on every bit, costs a
   mux per bit plus the hold-fix delay cells that each bit's short Q -> mux -> D loop
   needs (the step 3 GDS run spent ~1,400 delay cells there). The flip-flops reset
   asynchronously from rst_n, so the clock need not run during reset; IHP has no
   set flip-flop, so each word stores [value xor reset_value] and resets to 0, which
   costs an inverter on each bit whose reset value is 1. Cyclesim has one clock, so
   simulation builds the equivalent enable-register model instead. src/cells.v
   declares the gate cell for synthesis and models it for RTL simulation.

   There is no read-back path: the map holds about 1,000 bits, and a read mux over them
   costs about as much area as a fifth of the registers themselves. Add one here if
   silicon bring-up needs it. *)

open! Core
open Hardcaml
open Signal
module Map = Regmap

module Write = struct
  type 'a t =
    { enable : 'a
    ; thread : 'a [@bits Map.thread_bits]
    ; address : 'a [@bits 16]
    ; data : 'a [@bits Map.word_bits]
    }
  [@@deriving hardcaml]
end

type t =
  { words : (string * int * int, Signal.t) Hashtbl.Poly.t (** (reg, thread, index) *)
  ; write : Signal.t Write.t
  }

let copies (r : Map.reg) =
  match r.scope with
  | Chip -> [ 0 ]
  | Thread -> List.init Params.threads ~f:Fn.id
;;

(* High while the host writes word [index] of [r] (for [thread], in the thread block). *)
let hit (w : Signal.t Write.t) (r : Map.reg) ~thread ~index =
  let at_address = w.enable &: (w.address ==:. r.base + index) in
  match r.scope with
  | Chip -> at_address
  | Thread -> at_address &: (w.thread ==:. thread)
;;

(* A clock that pulses only on cycles when [enable] is high (glitch-free: the cell
   latches [enable] while the clock is low). *)
let clock_gate ~clock ~enable =
  let o =
    Instantiation.create
      ()
      ~name:"sg13cmos5l_lgcp_1"
      ~inputs:[ "CLK", clock; "GATE", enable ]
      ~outputs:[ "GCLK", 1 ]
  in
  Core.Map.find_exn o "GCLK"
;;

(* One stored word. [spec] is the design's spec with the clear value set to [reset]. *)
let word spec ~reset ~enable d =
  if Tt.Target.is_simulation ()
  then reg spec ~enable d
  else (
    let width = Signal.width d in
    let reset = of_int ~width reset in
    (* Reset on rst_n low. Its own net (not the synchronous clear), so no net is used
       both as a synchronous and an asynchronous reset. *)
    let gated =
      Reg_spec.override
        (Reg_spec.create
           ~reset:~:(Reg_spec.clear spec)
           ()
           ~clock:(clock_gate ~clock:(Reg_spec.clock spec) ~enable))
        ~reset_edge:Falling
    in
    reg gated (d ^: reset) ^: reset)
;;

let create spec (write : Signal.t Write.t) =
  let words = Hashtbl.Poly.create () in
  List.iter Map.all ~f:(fun r ->
    match r.storage with
    | Window -> ()
    | Stored ->
      let width = List.sum (module Int) r.fields ~f:(fun f -> f.width) in
      let reset = Map.Image.reset_word r in
      let spec = Reg_spec.override spec ~clear_to:(of_int ~width reset) in
      let reset = reset land ((1 lsl width) - 1) in
      List.iter (copies r) ~f:(fun thread ->
        for index = 0 to r.count - 1 do
          let q =
            word
              spec
              ~reset
              ~enable:(hit write r ~thread ~index)
              (select write.data (width - 1) 0)
          in
          let name =
            match r.scope with
            | Chip -> sprintf "cfg_%s_%d" r.name index
            | Thread -> sprintf "cfg_t%d_%s_%d" thread r.name index
          in
          Hashtbl.set words ~key:(r.name, thread, index) ~data:(q -- name)
        done));
  { words; write }
;;

let get t ?thread ?(index = 0) (f : Map.field) =
  let r = Map.reg_of f in
  let thread =
    match r.scope, thread with
    | Chip, None -> 0
    | Thread, Some th -> th
    | Chip, Some _ | Thread, None ->
      raise_s [%message "Registers.get: thread given for chip field or missing" f.reg_name]
  in
  match Hashtbl.find t.words (r.name, thread, index) with
  | Some q -> select q (f.lo + f.width - 1) f.lo
  | None -> raise_s [%message "Registers.get: not a stored field" f.reg_name (index : int)]
;;

let window_write t ~thread ?(index = 0) (r : Map.reg) =
  (match r.storage with
   | Window -> ()
   | Stored -> raise_s [%message "Registers.window_write: not a window" r.name]);
  hit t.write r ~thread ~index
;;

let window_data t = t.write.data
