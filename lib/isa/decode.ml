(* 16-bit word -> fields, as Hardcaml signals.
   Plan: board 19, roadmap step 1.

   The RTL decoder that barrel/decode_regs.ml instantiates. Purely combinational.
   Bit positions and legal codes come from Spec.Encoding, so this file holds no
   numbers of its own. Every field is sliced for every word; the consumer looks at
   the ones its opcode uses. [illegal] is high for exactly the words that
   Encode.of_word rejects (reserved codes, nonzero spare bits). *)

open! Core
open Hardcaml
open Signal
module E = Spec.Encoding
module L = Spec.Encoding.Layout

module I = struct
  type 'a t = { instr : 'a [@bits E.instr_width] } [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { opcode : 'a [@bits L.width L.opcode]
    ; bank : 'a [@bits L.width L.bank]
    ; delay_sideset : 'a [@bits L.width L.delay_sideset]
    ; wait_type : 'a [@bits L.width L.wait_type]
    ; wait_selector : 'a [@bits L.width L.wait_selector]
    ; in_src : 'a [@bits L.width L.in_src]
    ; in_count_m1 : 'a [@bits L.width L.in_count]
    ; out_dst : 'a [@bits L.width L.out_dst]
    ; out_count_m1 : 'a [@bits L.width L.out_count]
    ; set_dst : 'a [@bits L.width L.set_dst]
    ; set_value : 'a [@bits L.width L.set_value]
    ; mov_dir : 'a [@bits L.width L.mov_dir]
    ; mov_reg : 'a [@bits L.width L.mov_reg]
    ; mov_port : 'a [@bits L.width L.mov_port]
    ; mov_tag : 'a [@bits L.width L.mov_tag]
    ; ldi_reg : 'a [@bits L.width L.ldi_reg]
    ; ldi_byte : 'a [@bits L.width L.ldi_byte]
    ; ldi_value : 'a [@bits L.width L.ldi_value]
    ; alu_fn : 'a [@bits L.width L.alu_fn]
    ; alu_rx : 'a [@bits L.width L.alu_rx]
    ; alu_ry : 'a [@bits L.width L.alu_ry]
    ; alu_dest : 'a [@bits L.width L.alu_dest]
    ; jmp_cond : 'a [@bits L.width L.jmp_cond]
    ; jmp_target : 'a [@bits L.width L.jmp_target]
    ; illegal : 'a
    }
  [@@deriving hardcaml]
end

let create (_scope : Scope.t) ({ instr } : _ I.t) : _ O.t =
  let get (f : L.field) = select instr f.hi f.lo in
  (* High when the field holds a code that has a constructor in [table]. *)
  let has_code (table : _ E.table) f =
    let s = get f in
    List.map table.codes ~f:(fun (_, k) -> s ==:. k) |> reduce ~f:( |: )
  in
  let zero f = get f ==:. 0 in
  let legal_for_opcode =
    [ E.op_wait, has_code E.wait_type L.wait_type
    ; E.op_in, has_code E.in_src L.in_src
    ; E.op_out, has_code E.out_dst L.out_dst
    ; E.op_set, has_code E.set_dst L.set_dst
    ; E.op_mov, has_code E.port L.mov_port &: zero L.mov_spare
    ; E.op_ldi, zero L.ldi_spare
    ; E.op_alu, has_code E.alu_fn L.alu_fn &: zero L.alu_spare
    ; E.op_jmp, vdd
    ]
    |> List.sort ~compare:(fun (a, _) (b, _) -> Int.compare a b)
    |> List.map ~f:snd
  in
  { opcode = get L.opcode
  ; bank = get L.bank
  ; delay_sideset = get L.delay_sideset
  ; wait_type = get L.wait_type
  ; wait_selector = get L.wait_selector
  ; in_src = get L.in_src
  ; in_count_m1 = get L.in_count
  ; out_dst = get L.out_dst
  ; out_count_m1 = get L.out_count
  ; set_dst = get L.set_dst
  ; set_value = get L.set_value
  ; mov_dir = get L.mov_dir
  ; mov_reg = get L.mov_reg
  ; mov_port = get L.mov_port
  ; mov_tag = get L.mov_tag
  ; ldi_reg = get L.ldi_reg
  ; ldi_byte = get L.ldi_byte
  ; ldi_value = get L.ldi_value
  ; alu_fn = get L.alu_fn
  ; alu_rx = get L.alu_rx
  ; alu_ry = get L.alu_ry
  ; alu_dest = get L.alu_dest
  ; jmp_cond = get L.jmp_cond
  ; jmp_target = get L.jmp_target
  ; illegal = ~:(mux (get L.opcode) legal_for_opcode)
  }
;;

let hierarchical scope i =
  let module H = Hierarchy.In_scope (I) (O) in
  H.hierarchical ~scope ~name:"isa_decode" create i
;;
