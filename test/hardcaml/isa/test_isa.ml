(* ISA tests.
   Plan: roadmap step 1.

   Encode/decode round trips (docs/design.md section 5.4), and the RTL decoder
   against the software decoder for every 16-bit word. *)

open! Core
open Hardcaml
open EXPEM.Isa
module L = Spec.Encoding.Layout

let%expect_test "random legal instructions round-trip" =
  let st = Random.State.make [| 1 |] in
  let n = 100_000 in
  for _ = 1 to n do
    let i = Isa_gen.instr st in
    match Encode.of_word (Encode.to_word i) with
    | Ok i' when Spec.equal_instr i i' -> ()
    | r -> raise_s [%message "round trip failed" (i : Spec.instr) (r : Spec.instr Or_error.t)]
  done;
  printf "%d ok\n" n;
  [%expect {| 100000 ok |}]
;;

let%expect_test "every legal word re-encodes to itself" =
  let legal = ref 0 in
  for w = 0 to 0xFFFF do
    match Encode.of_word w with
    | Error _ -> ()
    | Ok i ->
      incr legal;
      let w' = Encode.to_word i in
      if w <> w' then raise_s [%message "re-encode differs" (w : int) (w' : int) (i : Spec.instr)]
  done;
  printf "%d of 65536 words are legal\n" !legal;
  [%expect {| 34112 of 65536 words are legal |}]
;;

let%expect_test "examples" =
  let show i = printf "%04x  %s\n" (Encode.to_word i) (Sexp.to_string [%sexp (i : Spec.instr)]) in
  show (Compute { bank = Bank0; op = Ldi { reg = R1; byte = High_byte; value = 0xAB } });
  show (Compute { bank = Bank1; op = Jmp { cond = Jmp_pin_high; target = 0x42 } });
  show (Compute { bank = Bank0; op = Mov { dir = To_reg; reg = R2; port = Port_mem R3; tag = Data } });
  show (Io { bank = Bank0; delay_sideset = 3; op = Out { dst = Tx_channel; count = 16 } });
  [%expect
    {|
    a756  (Compute(bank Bank0)(op(Ldi(reg R1)(byte High_byte)(value 171))))
    f942  (Compute(bank Bank1)(op(Jmp(cond Jmp_pin_high)(target 66))))
    8c30  (Compute(bank Bank0)(op(Mov(dir To_reg)(reg R2)(port(Port_mem R3))(tag Data))))
    41af  (Io(bank Bank0)(delay_sideset 3)(op(Out(dst Tx_channel)(count 16))))
    |}]
;;

let%expect_test "invalid instructions are refused" =
  let try_ i =
    match Or_error.try_with (fun () -> Encode.to_word i) with
    | Ok w -> printf "0x%04x\n" w
    | Error e -> print_s [%sexp (e : Error.t)]
  in
  try_ (Io { bank = Bank0; delay_sideset = 0; op = In { src = In_pins; count = 0 } });
  try_ (Compute { bank = Bank0; op = Jmp { cond = Always; target = 256 } });
  print_s [%sexp (Encode.of_word 0xC01F : Spec.instr Or_error.t)];
  [%expect
    {|
    ((Io (bank Bank0) (delay_sideset 0) (op (In (src In_pins) (count 0))))
     "count 0 is not in 1..16")
    ((Compute (bank Bank0) (op (Jmp (cond Always) (target 256))))
     "target 256 is not in 0..255")
    (Error ((decoding (word 0xc01f)) "alu_spare bits are not 0"))
    |}]
;;

let%expect_test "RTL decoder matches the software decoder on all 65536 words" =
  let module Sim = Cyclesim.With_interface (Decode.I) (Decode.O) in
  let sim = Sim.create (Decode.create (Scope.create ~flatten_design:true ())) in
  let i = Cyclesim.inputs sim
  and o = Cyclesim.outputs sim in
  let fields : (string * L.field * Bits.t ref) list =
    [ "opcode", L.opcode, o.opcode
    ; "bank", L.bank, o.bank
    ; "delay_sideset", L.delay_sideset, o.delay_sideset
    ; "wait_type", L.wait_type, o.wait_type
    ; "wait_selector", L.wait_selector, o.wait_selector
    ; "in_src", L.in_src, o.in_src
    ; "in_count", L.in_count, o.in_count_m1
    ; "out_dst", L.out_dst, o.out_dst
    ; "out_count", L.out_count, o.out_count_m1
    ; "set_dst", L.set_dst, o.set_dst
    ; "set_value", L.set_value, o.set_value
    ; "mov_dir", L.mov_dir, o.mov_dir
    ; "mov_reg", L.mov_reg, o.mov_reg
    ; "mov_port", L.mov_port, o.mov_port
    ; "mov_tag", L.mov_tag, o.mov_tag
    ; "ldi_reg", L.ldi_reg, o.ldi_reg
    ; "ldi_byte", L.ldi_byte, o.ldi_byte
    ; "ldi_value", L.ldi_value, o.ldi_value
    ; "alu_fn", L.alu_fn, o.alu_fn
    ; "alu_rx", L.alu_rx, o.alu_rx
    ; "alu_ry", L.alu_ry, o.alu_ry
    ; "alu_dest", L.alu_dest, o.alu_dest
    ; "jmp_cond", L.jmp_cond, o.jmp_cond
    ; "jmp_target", L.jmp_target, o.jmp_target
    ]
  in
  for w = 0 to 0xFFFF do
    i.instr := Bits.of_int ~width:16 w;
    Cyclesim.cycle sim;
    let rtl_illegal = Bits.to_bool !(o.illegal)
    and sw_illegal = Result.is_error (Encode.of_word w) in
    if Bool.( <> ) rtl_illegal sw_illegal
    then raise_s [%message "illegal differs" (w : int) (rtl_illegal : bool)];
    List.iter fields ~f:(fun (name, f, port) ->
      if Bits.to_int !port <> L.get f w
      then raise_s [%message "field differs" name (w : int)])
  done;
  print_endline "ok";
  [%expect {| ok |}]
;;
