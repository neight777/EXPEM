(* Cyclesim tests for the full TT design. They run in milliseconds, so test behaviour
   here first and keep the cocotb tests (test/*.py) for the pin-level contract.

   In Cyclesim the SRAM is the Hardcaml model from Ihp.Sram (see Tt.Target).
   Add test_<thing>.ml files next to this one; `dune test` runs them and
   `dune promote` accepts new expected output. *)

open! Core
open Hardcaml
open EXPEM
module Sim = Tt.Sim

let cmd_read = 0b00
let cmd_addr = 0b01
let cmd_write_lo = 0b10
let cmd_write_hi = 0b11

let start () =
  let sim = Sim.create Project.create in
  Sim.reset sim ~cycles:10;
  Sim.cycle sim;
  sim
;;

(* One command per cycle. Cyclesim shows outputs after the edge, so no extra wait
   is needed (unlike cocotb). *)
let command ?(byte_sel = 0) sim cmd value =
  Sim.set_ui sim ((cmd lsl 6) lor byte_sel);
  Sim.set_uio sim value;
  Sim.cycle sim
;;

let write_word sim addr word =
  command sim cmd_addr addr;
  command sim cmd_write_lo (word land 0xFF);
  command sim cmd_write_hi (word lsr 8)
;;

let read_word sim addr =
  command sim cmd_addr addr;
  command sim cmd_read 0;
  command sim cmd_read 0;
  let lo = Sim.uo_out sim in
  command sim cmd_read 0 ~byte_sel:1;
  let hi = Sim.uo_out sim in
  (hi lsl 8) lor lo
;;

let%expect_test "every address holds its own word" =
  let sim = start () in
  let words = List.init 256 ~f:(fun a -> (a * 40503) land 0xFFFF) in
  List.iteri words ~f:(write_word sim);
  let bad =
    List.filter_mapi words ~f:(fun addr word ->
      let got = read_word sim addr in
      if got = word then None else Some (addr, got, word))
  in
  print_s [%message (bad : (int * int * int) list)];
  [%expect {| (bad ()) |}]
;;

let%expect_test "byte writes" =
  let sim = start () in
  write_word sim 0x55 0xABCD;
  command sim cmd_addr 0x55;
  command sim cmd_write_hi 0x12;
  let after_hi = read_word sim 0x55 in
  command sim cmd_addr 0x55;
  command sim cmd_write_lo 0x34;
  let after_lo = read_word sim 0x55 in
  printf "%04x %04x\n" after_hi after_lo;
  [%expect {| 12cd 1234 |}]
;;

let%expect_test "output holds during writes" =
  let sim = start () in
  write_word sim 0x55 0x1234;
  let first = read_word sim 0x55 in
  write_word sim 0xAA 0x5678;
  command sim cmd_read 0;
  let held = Sim.uo_out sim in
  let second = read_word sim 0xAA in
  printf "%04x %02x %04x\n" first held second;
  [%expect {| 1234 34 5678 |}]
;;

let%expect_test "writes are ignored during reset" =
  let sim = start () in
  write_word sim 0x00 0x0123;
  write_word sim 0xAA 0x5678;
  command sim cmd_addr 0xAA;
  (Sim.inputs sim).rst_n := Bits.gnd;
  command sim cmd_write_lo 0xFF;
  command sim cmd_write_hi 0xFF;
  (Sim.inputs sim).rst_n := Bits.vdd;
  command sim cmd_read 0;
  printf "%04x %04x\n" (read_word sim 0xAA) (read_word sim 0x00);
  [%expect {| 5678 0123 |}]
;;

let%expect_test "Verilog instantiates the SRAM macro as instance sram" =
  let verilog = Tt.Top.verilog Project.create in
  String.split_lines verilog
  |> List.filter ~f:(fun l -> String.is_substring l ~substring:"RM_IHPSG13")
  |> List.iter ~f:(fun l -> print_endline (String.strip l));
  let lines = String.split_lines verilog in
  (match List.findi lines ~f:(fun _ l -> String.is_substring l ~substring:"RM_IHPSG13") with
   | Some (n, _) -> print_endline (String.strip (List.nth_exn lines (n + 1)))
   | None -> ());
  [%expect {|
    RM_IHPSG13_1P_256x16_c2_bm_bist
    sram
    |}]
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
