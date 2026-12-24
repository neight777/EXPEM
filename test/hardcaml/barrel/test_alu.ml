(* ALU tests.
   Plan: roadmap step 4.

   The RTL ALU against the reference model (Isa.Model.alu): a few readable cases, then
   every function on edge values and random values with every combination of flags in. *)

open! Core
open Hardcaml
open EXPEM
module Alu = Barrel.Alu
module Spec = Isa.Spec
module Flags = Isa.Model.Flags
module Sim = Cyclesim.With_interface (Alu.I) (Alu.O)

(* A function that runs 1 operation on the RTL: (result, z, c). *)
let rtl_alu () =
  let sim = Sim.create (Alu.create (Scope.create ())) in
  let i = Cyclesim.inputs sim in
  let o = Cyclesim.outputs sim in
  fun fn ~x ~y ~z ~c ->
    i.operation
    := Bits.of_int
         ~width:Spec.Encoding.alu_fn.bits
         (Spec.Encoding.to_int Spec.Encoding.alu_fn fn);
    i.rX := Bits.of_int ~width:Params.reg_width x;
    i.rY := Bits.of_int ~width:Params.reg_width y;
    i.z_in := Bits.of_bool z;
    i.c_in := Bits.of_bool c;
    Cyclesim.cycle sim;
    Bits.to_int !(o.result), Bits.to_bool !(o.z_out), Bits.to_bool !(o.c_out)
;;

let%expect_test "examples" =
  let alu = rtl_alu () in
  let show ?(z = false) ?(c = false) (fn : Spec.alu_fn) x y =
    let result, z', c' = alu fn ~x ~y ~z ~c in
    printf
      "%-4s %04x %04x  z=%d c=%d  ->  %04x  z=%d c=%d\n"
      (Sexp.to_string [%sexp (fn : Spec.alu_fn)])
      x
      y
      (Bool.to_int z)
      (Bool.to_int c)
      result
      (Bool.to_int z')
      (Bool.to_int c')
  in
  show Add 0xFFFF 1;
  (* Sub: C = no borrow *)
  show Sub 5 3;
  show Sub 3 5;
  show Sub 5 5;
  (* Logic keeps C *)
  show And 0xF0F0 0x0F0F ~c:true;
  (* Shifts: C = last bit out; an amount of 0 (16 land 15) keeps C *)
  show Shl 0x8001 1;
  show Shr 0x8001 1;
  show Shl 0x8001 16 ~c:true;
  (* Copy keeps both flags *)
  show Copy 0x1234 0 ~c:true;
  [%expect {|
    Add  ffff 0001  z=0 c=0  ->  0000  z=1 c=1
    Sub  0005 0003  z=0 c=0  ->  0002  z=0 c=1
    Sub  0003 0005  z=0 c=0  ->  fffe  z=0 c=0
    Sub  0005 0005  z=0 c=0  ->  0000  z=1 c=1
    And  f0f0 0f0f  z=0 c=1  ->  0000  z=1 c=1
    Shl  8001 0001  z=0 c=0  ->  0002  z=0 c=1
    Shr  8001 0001  z=0 c=0  ->  4000  z=0 c=1
    Shl  8001 0010  z=0 c=1  ->  8001  z=0 c=1
    Copy 1234 0000  z=0 c=1  ->  0000  z=0 c=1
    |}]
;;

let%expect_test "RTL matches the model" =
  let alu = rtl_alu () in
  let st = Random.State.make [| 1 |] in
  let edges = [ 0; 1; 2; 15; 16; 17; 0x7FFF; 0x8000; 0xFFFE; 0xFFFF ] in
  let random () = Random.State.int st (1 lsl Params.reg_width) in
  let pairs =
    List.cartesian_product edges edges
    (* Every shift amount, then anything *)
    @ List.init 16 ~f:(fun n -> random (), n)
    @ List.init 2_000 ~f:(fun _ ->
      let x = random () in
      x, random ())
  in
  let checks = ref 0 in
  List.iter Spec.all_of_alu_fn ~f:(fun fn ->
    List.iter pairs ~f:(fun (x, y) ->
      List.iter (List.cartesian_product Bool.all Bool.all) ~f:(fun (z, c) ->
        let rtl = alu fn ~x ~y ~z ~c in
        let result, flags = Isa.Model.alu fn ~x ~y { Flags.clear with z; c } in
        let model = result, flags.z, flags.c in
        if not ([%equal: int * bool * bool] rtl model)
        then
          raise_s
            [%message
              "RTL differs from the model (result, z, c)"
                (fn : Spec.alu_fn)
                (x : int)
                (y : int)
                (z : bool)
                (c : bool)
                (rtl : int * bool * bool)
                (model : int * bool * bool)];
        incr checks)));
  printf "%d ok\n" !checks;
  [%expect {| 67712 ok |}]
;;
