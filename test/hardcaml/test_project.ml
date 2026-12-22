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

module H = Hostlink.Header

(* The host link through the TT pins: ui_in[0] SCK, ui_in[1] CS_n, ui_in[2] MOSI,
   uo_out[0] MISO. *)
let pins sim : Hostlink.Spi_host.pins =
  { set =
      (fun ~sck ~cs_n ~mosi ->
        Sim.set_ui sim (Bool.to_int sck lor (Bool.to_int cs_n lsl 1) lor (Bool.to_int mosi lsl 2)))
  ; miso = (fun () -> Sim.uo_out sim land 1 = 1)
  ; cycle = (fun () -> Sim.cycle sim)
  }
;;

let transfer sim words = Hostlink.Spi_host.transfer (pins sim) words

let read sim ~dest ~address ~length =
  transfer sim (H.read ~thread:0 ~dest ~address ~length)
  |> H.parse_read ~dest
  |> List.map ~f:(fun (w : H.tagged) -> sprintf "%04x" w.data)
;;

let%expect_test "after reset the host link answers with the chip id" =
  let sim = start () in
  print_s [%sexp (read sim ~dest:Status ~address:0 ~length:2 : string list)];
  [%expect {| (e701 0000) |}]
;;

let%expect_test "load a program into the instruction SRAM and read it back" =
  let sim = start () in
  let program = List.map ~f:EXPEM.Isa.Encode.to_word [ EXPEM.Isa.Spec.nop; EXPEM.Isa.Spec.nop ] @ [ 0xBEEF; 0x1234 ] in
  ignore (transfer sim (H.write ~thread:0 ~dest:Sram ~address:0 program) : int list);
  print_s [%sexp (read sim ~dest:Sram ~address:0 ~length:4 : string list)];
  [%expect {| (ce00 ce00 beef 1234) |}]
;;

let%expect_test "configuration writes reach the registers (parity on uio_out[7])" =
  let sim = start () in
  let parity () = (Sim.uio_out sim lsr 7) land 1 in
  let enable = Config.Regmap.Thread_regs.enable in
  let address = Config.Regmap.address enable ~index:0 in
  printf "after reset: parity %d, uio_oe %d\n" (parity ()) (Sim.uio_oe sim);
  (* thread 4: enable = 1 (1 bit set) -> parity 1; then enable + 1 start bit -> 0 *)
  ignore (transfer sim (H.write ~thread:4 ~dest:Config ~address [ 0x0001 ]) : int list);
  printf "1 bit set: parity %d\n" (parity ());
  ignore (transfer sim (H.write ~thread:4 ~dest:Config ~address [ 0x0003 ]) : int list);
  printf "2 bits set: parity %d\n" (parity ());
  [%expect
    {|
    after reset: parity 0, uio_oe 0
    1 bit set: parity 1
    2 bits set: parity 0
    |}]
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
