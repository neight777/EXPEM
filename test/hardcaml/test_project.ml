(* Cyclesim tests for the full TT design. They run in milliseconds, so test behaviour
   here first and keep the cocotb tests (test/*.py) for the pin-level contract.

   Add test_<thing>.ml files next to this one; `dune test` runs them and
   `dune promote` accepts new expected output. *)

open! Core
open Hardcaml
open EXPEM
module Sim = Tt.Sim

let start () =
  let sim = Sim.create Project.create in
  Sim.reset sim;
  sim
;;

let%expect_test "ui_in reaches uo_out three cycles later" =
  let sim = start () in
  Sim.set_ui sim 0xA5;
  let seen = ref [] in
  for _ = 1 to 4 do
    Sim.cycle sim;
    seen := Sim.uo_out sim :: !seen
  done;
  let seen = List.rev !seen in
  print_s [%message (seen : int list)];
  [%expect {| (seen (0 0 165 165)) |}]
;;

let%expect_test "uio[4] high inverts the output" =
  let sim = start () in
  Sim.set_ui sim 0xA5;
  Sim.set_uio sim 0b0001_0000;
  Sim.cycle sim ~n:3;
  printf "%02x\n" (Sim.uo_out sim);
  [%expect {| 5a |}]
;;

let%expect_test "uio[3:0] drive a counter, uio[7:4] are inputs" =
  let sim = start () in
  let counts = ref [] in
  for _ = 1 to 18 do
    Sim.cycle sim;
    counts := Sim.uio_out sim :: !counts
  done;
  print_s [%message "" ~uio_oe:(Sim.uio_oe sim : int) ~uio_out:(List.rev !counts : int list)];
  [%expect {| ((uio_oe 15) (uio_out (1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 0 1 2))) |}]
;;

let%expect_test "Verilog keeps the SRAM macro as instance sram" =
  let lines = String.split_lines (Tt.Top.verilog Project.create) in
  List.iteri lines ~f:(fun n l ->
    if String.is_substring l ~substring:"RM_IHPSG13"
    then printf "%s %s\n" (String.strip l) (String.strip (List.nth_exn lines (n + 1))));
  [%expect {| RM_IHPSG13_1P_256x16_c2_bm_bist sram |}]
;;

let%expect_test "generated top module exposes exactly the TT ports" =
  (* Unused inputs must still be ports (Hardcaml adds them as phantom inputs). *)
  let verilog = Tt.Top.verilog Project.create in
  let header =
    String.substr_index_exn verilog ~pattern:("module " ^ Tt.Top.name ^ " (")
    |> String.drop_prefix verilog
  in
  let ports =
    String.sub header ~pos:0 ~len:(String.substr_index_exn header ~pattern:");")
    |> String.split_lines
    |> List.tl_exn
    |> List.map ~f:(fun l -> String.strip l |> String.chop_suffix_if_exists ~suffix:",")
    |> List.filter ~f:(Fn.non String.is_empty)
    |> List.sort ~compare:String.compare
  in
  print_s [%message (ports : string list)];
  [%expect {| (ports (clk ena rst_n ui_in uio_in uio_oe uio_out uo_out)) |}]
;;
