(* Reads Tiny Tapeout's info.yaml and prints an OCaml module exposing the values the
   Hardcaml design needs. Only the stdlib is used, so this stays a fast build step.

   info.yaml is the single source of truth: change [top_module] there and the
   generated Verilog, the testbench and the GDS flow all follow. *)

let read_lines file =
  let ic = open_in file in
  let rec loop acc =
    match input_line ic with
    | line -> loop (line :: acc)
    | exception End_of_file ->
      close_in ic;
      List.rev acc
  in
  loop []
;;

let strip_comment s =
  (* Values we read never contain '#', so dropping everything after it is safe. *)
  match String.index_opt s '#' with
  | Some i -> String.sub s 0 i
  | None -> s
;;

let unquote s =
  let s = String.trim s in
  let n = String.length s in
  if n >= 2
     && ((s.[0] = '"' && s.[n - 1] = '"') || (s.[0] = '\'' && s.[n - 1] = '\''))
  then String.sub s 1 (n - 2)
  else s
;;

(* Finds "  key: value" anywhere in the file (keys we need are unique). *)
let find_key lines key =
  let prefix = key ^ ":" in
  List.find_map
    (fun line ->
      let t = String.trim line in
      if String.length t >= String.length prefix
         && String.sub t 0 (String.length prefix) = prefix
      then (
        let rest = String.sub t (String.length prefix) (String.length t - String.length prefix) in
        Some (unquote (strip_comment rest)))
      else None)
    lines
;;

let is_identifier s =
  s <> ""
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
         | _ -> false)
       s
;;

let () =
  let file =
    match Sys.argv with
    | [| _; file |] -> file
    | _ ->
      prerr_endline "usage: gen_project_info <info.yaml>";
      exit 2
  in
  let lines = read_lines file in
  let top_module =
    match find_key lines "top_module" with
    | Some s when is_identifier s -> s
    | Some s ->
      Printf.eprintf "%s: top_module %S is not a valid Verilog identifier\n" file s;
      exit 1
    | None ->
      Printf.eprintf "%s: no top_module found\n" file;
      exit 1
  in
  if not (String.length top_module > 6 && String.sub top_module 0 6 = "tt_um_")
  then (
    Printf.eprintf "%s: top_module %S must start with \"tt_um_\"\n" file top_module;
    exit 1);
  let clock_hz =
    match find_key lines "clock_hz" with
    | Some s -> (try int_of_string s with _ -> 0)
    | None -> 0
  in
  Printf.printf "(* Generated from info.yaml by tools/gen_project_info.ml. Do not edit. *)\n\n";
  Printf.printf "(** Verilog name of the Tiny Tapeout top module ([project.top_module]). *)\n";
  Printf.printf "let top_module = %S\n\n" top_module;
  Printf.printf "(** Target clock frequency in Hz ([project.clock_hz]); 0 if unspecified. *)\n";
  Printf.printf "let clock_hz = %d\n" clock_hz
;;
