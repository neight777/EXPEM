(** Module naming for hierarchical designs.

    All Tiny Tapeout projects end up in the same chip, so every Verilog module needs a
    globally unique name. [module_name "counter"] yields ["tt_um_<project>_counter"],
    using the top module name from info.yaml. *)

let top_module = Project_info.top_module
let module_name name = top_module ^ "_" ^ name
