(* Instruction <-> 16-bit word, in software.
   Plan: board 19, roadmap step 1.

   Used by the assembler and the reference model. Every code and bit position comes
   from Spec.Encoding. [of_word] accepts exactly the words the RTL decoder
   (decode.ml) marks legal: reserved codes and nonzero spare bits are errors. Round-trip
   and exhaustive tests against decode.ml live in test/hardcaml/isa/. *)

open! Core
open Spec
module E = Spec.Encoding
module L = Spec.Encoding.Layout

let to_word instr =
  Or_error.ok_exn (validate instr);
  let code table x = E.to_int table x in
  let fields =
    match instr with
    | Io { bank; delay_sideset; op } ->
      let opcode, operands =
        match op with
        | Wait { kind; selector } ->
          E.op_wait, [ L.wait_type, code E.wait_type kind; L.wait_selector, selector ]
        | In { src; count } -> E.op_in, [ L.in_src, code E.in_src src; L.in_count, count - 1 ]
        | Out { dst; count } ->
          E.op_out, [ L.out_dst, code E.out_dst dst; L.out_count, count - 1 ]
        | Set { dst; value } -> E.op_set, [ L.set_dst, code E.set_dst dst; L.set_value, value ]
      in
      (L.opcode, opcode)
      :: (L.bank, code E.bank bank)
      :: (L.delay_sideset, delay_sideset)
      :: operands
    | Compute { bank; op } ->
      let opcode, operands =
        match op with
        | Mov { dir; reg; port; tag } ->
          ( E.op_mov
          , [ L.mov_dir, code E.mov_dir dir
            ; L.mov_reg, code E.reg reg
            ; L.mov_port, code E.port port
            ; L.mov_tag, code E.fifo_tag tag
            ] )
        | Ldi { reg; byte; value } ->
          ( E.op_ldi
          , [ L.ldi_reg, code E.reg reg; L.ldi_byte, code E.byte_sel byte; L.ldi_value, value ]
          )
        | Alu { fn; rx; ry; dest } ->
          ( E.op_alu
          , [ L.alu_fn, code E.alu_fn fn
            ; L.alu_rx, code E.reg rx
            ; L.alu_ry, code E.reg ry
            ; L.alu_dest, code E.alu_dest dest
            ] )
        | Jmp { cond; target } ->
          E.op_jmp, [ L.jmp_cond, code E.jmp_cond cond; L.jmp_target, target ]
      in
      (L.opcode, opcode) :: (L.bank, code E.bank bank) :: operands
  in
  List.fold fields ~init:0 ~f:(fun word (f, v) -> word lor L.put f v)
;;

let of_word word =
  let open Or_error.Let_syntax in
  if word < 0 || word >= 1 lsl E.instr_width
  then Or_error.errorf "word 0x%x is wider than %d bits" word E.instr_width
  else (
    let get f = L.get f word in
    let decode table f = E.of_int table (get f) in
    let spare_zero f =
      if get f = 0 then Ok () else Or_error.errorf "%s bits are not 0" f.L.name
    in
    let%bind bank = decode E.bank L.bank in
    let opcode = get L.opcode in
    let io op = Io { bank; delay_sideset = get L.delay_sideset; op } in
    let compute op = Compute { bank; op } in
    Or_error.tag_s
      ~tag:[%message "decoding" ~word:(sprintf "0x%04x" word : string)]
      (if opcode = E.op_wait
       then (
         let%map kind = decode E.wait_type L.wait_type in
         io (Wait { kind; selector = get L.wait_selector }))
       else if opcode = E.op_in
       then (
         let%map src = decode E.in_src L.in_src in
         io (In { src; count = get L.in_count + 1 }))
       else if opcode = E.op_out
       then (
         let%map dst = decode E.out_dst L.out_dst in
         io (Out { dst; count = get L.out_count + 1 }))
       else if opcode = E.op_set
       then (
         let%map dst = decode E.set_dst L.set_dst in
         io (Set { dst; value = get L.set_value }))
       else if opcode = E.op_mov
       then (
         let%bind () = spare_zero L.mov_spare in
         let%map dir = decode E.mov_dir L.mov_dir
         and reg = decode E.reg L.mov_reg
         and port = decode E.port L.mov_port
         and tag = decode E.fifo_tag L.mov_tag in
         compute (Mov { dir; reg; port; tag }))
       else if opcode = E.op_ldi
       then (
         let%bind () = spare_zero L.ldi_spare in
         let%map reg = decode E.reg L.ldi_reg
         and byte = decode E.byte_sel L.ldi_byte in
         compute (Ldi { reg; byte; value = get L.ldi_value }))
       else if opcode = E.op_alu
       then (
         let%bind () = spare_zero L.alu_spare in
         let%map fn = decode E.alu_fn L.alu_fn
         and rx = decode E.reg L.alu_rx
         and ry = decode E.reg L.alu_ry
         and dest = decode E.alu_dest L.alu_dest in
         compute (Alu { fn; rx; ry; dest }))
       else (
         let%map cond = decode E.jmp_cond L.jmp_cond in
         compute (Jmp { cond; target = get L.jmp_target }))))
;;
