(* Random legal instructions, for round-trip tests and (from roadmap step 4)
   constrained-random programs against the reference model. Deterministic: pass a
   seeded Random.State.t. *)

open! Core
open EXPEM.Isa.Spec

let pick st l = List.nth_exn l (Random.State.int st (List.length l))
let int_in st (lo, hi) = lo + Random.State.int st (hi - lo + 1)

let io_op st =
  match Random.State.int st 4 with
  | 0 -> Wait { kind = pick st all_of_wait_type; selector = int_in st Range.wait_selector }
  | 1 -> In { src = pick st all_of_in_src; count = int_in st Range.count }
  | 2 -> Out { dst = pick st all_of_out_dst; count = int_in st Range.count }
  | _ -> Set { dst = pick st all_of_set_dst; value = int_in st Range.set_value }
;;

let compute_op st =
  match Random.State.int st 4 with
  | 0 ->
    Mov
      { dir = pick st all_of_mov_dir
      ; reg = pick st all_of_reg
      ; port = pick st all_of_port
      ; tag = pick st all_of_fifo_tag
      }
  | 1 ->
    Ldi { reg = pick st all_of_reg; byte = pick st all_of_byte_sel; value = int_in st Range.ldi_value }
  | 2 ->
    Alu
      { fn = pick st all_of_alu_fn
      ; rx = pick st all_of_reg
      ; ry = pick st all_of_reg
      ; dest = pick st all_of_alu_dest
      }
  | _ -> Jmp { cond = pick st all_of_jmp_cond; target = int_in st Range.jmp_target }
;;

let instr st =
  let bank = pick st all_of_bank in
  if Random.State.bool st
  then Io { bank; delay_sideset = int_in st Range.delay_sideset; op = io_op st }
  else Compute { bank; op = compute_op st }
;;
