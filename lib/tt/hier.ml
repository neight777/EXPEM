(** Hierarchical instantiation with project-unique module names.

    Use this in place of [Hierarchy.In_scope (I) (O)] in every component:

    {[
      let hierarchical ?instance scope =
        let module H = Tt.Hier.Make (I) (O) in
        H.hierarchical ?instance ~scope ~name:"counter" create
    ]}

    When the scope is hierarchical (Verilog generation) this emits a separate module
    named [tt_um_<project>_counter]; when flat (simulation) it is inlined. *)

open! Core
open Hardcaml

module Make (I : Interface.S) (O : Interface.S) = struct
  module H = Hierarchy.In_scope (I) (O)

  type create = H.create

  let hierarchical ?instance ~scope ~name (create : create) =
    H.hierarchical ?instance ~scope ~name:(Naming.module_name name) create
  ;;
end
