(* Render the Tiny Tapeout design (EXPEM.Project.create) to Verilog.

   The file is only rewritten when its contents change, so timestamps and git status
   stay quiet. Run through `make verilog`, which also updates info.yaml. *)

open! Core

let () =
  let output = ref "" in
  let flatten = ref false in
  let check = ref false in
  let spec =
    [ "-o", Arg.Set_string output, "FILE  Write Verilog to FILE (default: stdout)"
    ; "-flatten", Arg.Set flatten, " Inline all sub-modules into the top module"
    ; ( "-check"
      , Arg.Set check
      , " Do not write; exit 1 if FILE is missing or out of date" )
    ; ( "-print-top"
      , Arg.Unit
          (fun () ->
            print_endline EXPEM.Tt.Naming.top_module;
            exit 0)
      , " Print the top module name and exit" )
    ]
  in
  Arg.parse (Arg.align spec) (fun a -> raise (Arg.Bad ("unexpected argument " ^ a))) "generate [options]";
  let verilog = EXPEM.Tt.Top.verilog ~flatten:!flatten EXPEM.Project.create in
  match !output with
  | "" -> Out_channel.output_string stdout verilog
  | file ->
    let current =
      if Stdlib.Sys.file_exists file then Some (In_channel.read_all file) else None
    in
    let up_to_date = Option.equal String.equal current (Some verilog) in
    if !check
    then (
      if not up_to_date
      then (
        eprintf "%s is out of date: run `make verilog`\n" file;
        exit 1))
    else if not up_to_date
    then (
      Out_channel.write_all file ~data:verilog;
      eprintf "wrote %s\n" file)
    else eprintf "%s is up to date\n" file
;;
