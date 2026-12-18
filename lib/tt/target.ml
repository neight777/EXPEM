(** What the design is being built for.

    Hard macros (e.g. the IHP SRAM, {!Ihp.Sram}) only exist as black boxes in the
    Verilog, which Cyclesim cannot simulate, so such components build a Hardcaml model
    when [is_simulation ()] and instantiate the real macro otherwise.

    You never set this yourself: {!Sim.create} selects [Simulation] and {!Top.circuit}
    (used by [make verilog]) selects [Synthesis] before calling your [create]. *)

type t =
  | Synthesis
  | Simulation

let current = ref Synthesis
let is_simulation () =
  match !current with
  | Simulation -> true
  | Synthesis -> false
;;

let with_ t f =
  current := t;
  f ()
;;
