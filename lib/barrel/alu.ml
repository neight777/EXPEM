(* Shared ALU.
   Plan: board 3 and 19, roadmap step 4.

   add, sub, and, or, xor, shl, shr; flags Z and C. *)

open! Core
open Hardcaml
open Signal
module S = Isa.Spec
module E = Isa.Spec.Encoding

module I = struct
   type 'a t = 
   { operation : 'a [@bits E.alu_fn.bits]
   ; rX : 'a [@bits Params.reg_width]
   ; rY : 'a [@bits Params.reg_width]
   ; z_in : 'a 
   ; c_in : 'a
   }
  [@@deriving hardcaml]
end

module O = struct
   type 'a t = 
   { result : 'a [@bits Params.reg_width]
   ; z_out : 'a 
   ; c_out : 'a  
   }
  [@@deriving hardcaml]
end

let create (_scope : Scope.t) (i : _ I.t) : _ O.t = 
   (*calculate shift amount from low 4 bits of rY*)
   let shift_amount = sel_bottom i.rY 4 in 
   let is fn = i.operation ==:. E.to_int E.alu_fn fn in
   let y = mux2 (is Sub) ~:(i.rY) i.rY in
   let sum_ext = (gnd @: i.rX @: vdd) +: (gnd @: y @: is Sub) in
   let sum = select sum_ext Params.reg_width 1 in
   let carry_out = msb sum_ext in
   let result_of (fn : S.alu_fn) = 
      match fn with 
      | Add | Sub -> sum
      | And -> i.rX &: i.rY
      | Or -> i.rX |: i.rY
      | Xor -> i.rX ^: i.rY
      | Shl -> log_shift sll i.rX shift_amount
      | Shr -> log_shift srl i.rX shift_amount
      | Copy -> i.rY in
   let carry_of (fn : S.alu_fn) =
   let unless_zero c = mux2 (shift_amount ==:. 0) i.c_in c in
      match fn with
      | Add | Sub -> carry_out
      | And | Or | Xor | Copy -> i.c_in
      | Shl -> unless_zero (msb (log_shift sll (gnd @: i.rX) shift_amount))
      | Shr -> unless_zero (lsb (log_shift srl (i.rX @: gnd) shift_amount)) in
   let select_op f =
      mux i.operation (List.init (1 lsl E.alu_fn.bits) ~f:(fun code ->
      f (ok_exn (E.of_int E.alu_fn code)))) in
   let result = select_op result_of in
   { result
   ; z_out = mux2 (is Copy) i.z_in (result ==:. 0)
   ; c_out = select_op carry_of
   }
   ;;
