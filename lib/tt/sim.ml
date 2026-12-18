(** Cycle-accurate simulation of a full TT design in OCaml (Hardcaml Cyclesim).

    {[
      let sim = Tt.Sim.create Project.create in
      Tt.Sim.reset sim;
      Tt.Sim.set_ui sim 0b1;
      Tt.Sim.cycle sim ~n:3;
      printf "%d\n" (Tt.Sim.uo_out sim)
    ]}

    Pass [~waves:true] to get a waveform for printing in expect tests, or [~vcd:"x.vcd"]
    to write a VCD file for GTKWave or Surfer. *)

open! Core
open Hardcaml
module Waveform = Hardcaml_waveterm.Waveform
module S = Cyclesim.With_interface (Pins.I) (Pins.O)

type t =
  { sim : S.t
  ; waves : Waveform.t option
  ; vcd : Out_channel.t option
  }

let create ?(waves = false) ?vcd ?(flatten = true) (create : Pins.create) =
  let scope = Scope.create ~flatten_design:flatten () in
  let sim =
    Target.with_ Simulation (fun () ->
      S.create ~config:Cyclesim.Config.trace_all (create scope))
  in
  let vcd = Option.map vcd ~f:Out_channel.create in
  let sim = Option.value_map vcd ~default:sim ~f:(fun oc -> Vcd.wrap oc sim) in
  let waves, sim =
    if waves
    then (
      let w, sim = Waveform.create sim in
      Some w, sim)
    else None, sim
  in
  let t = { sim; waves; vcd } in
  let i = Cyclesim.inputs sim in
  i.ena := Bits.vdd;
  i.rst_n := Bits.vdd;
  t
;;

let inputs t = Cyclesim.inputs t.sim
let outputs t = Cyclesim.outputs t.sim

let cycle ?(n = 1) t =
  for _ = 1 to n do
    Cyclesim.cycle t.sim
  done
;;

(** Hold [rst_n] low for [cycles] clock cycles, then release it. *)
let reset ?(cycles = 2) t =
  (inputs t).rst_n := Bits.gnd;
  cycle t ~n:cycles;
  (inputs t).rst_n := Bits.vdd
;;

let set_ui t v = (inputs t).ui_in := Bits.of_int ~width:8 v
let set_uio t v = (inputs t).uio_in := Bits.of_int ~width:8 v
let uo_out t = Bits.to_int !((outputs t).uo_out)
let uio_out t = Bits.to_int !((outputs t).uio_out)
let uio_oe t = Bits.to_int !((outputs t).uio_oe)

let waves_exn t =
  match t.waves with
  | Some w -> w
  | None -> raise_s [%message "Tt.Sim: created without ~waves:true"]
;;

(** Flush and close the VCD file, if one was requested. *)
let finish t = Option.iter t.vcd ~f:Out_channel.close
