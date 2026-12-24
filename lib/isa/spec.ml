open Core

type reg = R0 | R1 | R2 | R3 [@@deriving sexp, compare, equal, enumerate]
type bank = Bank0 | Bank1 [@@deriving sexp, compare, equal, enumerate]

(* I/O Format sub-types *)
type wait_type =
  | Pin_high | Pin_low | Pin_rising | Pin_falling | Timer | Fifo | Event
[@@deriving sexp, compare, equal, enumerate]

type in_src = In_pins | Rx_channel | In_nothing [@@deriving sexp, compare, equal, enumerate]
type out_dst = Out_pins | Out_pindirs | Tx_channel | Out_nothing [@@deriving sexp, compare, equal, enumerate]
type set_dst = Set_pins | Set_pindirs | Set_events [@@deriving sexp, compare, equal, enumerate]

type io_op =
  | Wait of { kind : wait_type; selector : int } (* selector selects thing to wait for *)
  | In   of { src : in_src; count : int }        (* count is length of bits being moved *)
  | Out  of { dst : out_dst; count : int }       
  | Set  of { dst : set_dst; value : int }       (*vlaue is 5 bits*)
[@@deriving sexp, compare, equal]

(* Compute Format sub-types *)
type mov_dir = From_reg | To_reg [@@deriving sexp, compare, equal, enumerate]
type fifo_tag = Data | End_of_message | Header | Status [@@deriving sexp, compare, equal, enumerate]
type byte_sel = Low_byte | High_byte [@@deriving sexp, compare, equal, enumerate]

(* Copy: rx := ry (flags unchanged). It gives the register-to-register move that MOV
   lacks (MOV moves between a register and a port), so it also serves for
   rX = rY op rZ (copy, then op) and for nop (copy r0, r0). *)
(* Shl/Shr: rx := rx shifted by the low 4 bits of ry (0-15). *)
type alu_fn = Add | Sub | And | Or | Xor | Shl | Shr | Copy
[@@deriving sexp, compare, equal, enumerate]

(* Flags_only: set the flags, keep rx (compare = sub, flags only). *)
type alu_dest = Write_rx | Flags_only [@@deriving sexp, compare, equal, enumerate]

type jmp_cond =
  | Always | Call | Return | Z | Not_z | C | Not_c | T | A
  | Jmp_pin_high | Jmp_pin_low | R1_dec_nz | R2_dec_nz | Osr_empty | Header_match | Crc_good
[@@deriving sexp, compare, equal, enumerate]

(* MOV ports. Port_mem r is the data-memory word whose address is the value of r:
   r is only the pointer, the word itself is in the data SRAM. *)
type port =
  | Port_mem of reg | Port_fifo | Port_isr | Port_osr | Port_timer | Port_timestamp
  | Port_crc | Port_status | Port_armed_reply | Port_events
[@@deriving sexp, compare, equal, enumerate]

type compute_op =
  | Mov of { dir : mov_dir; reg : reg; port : port; tag : fifo_tag }
  | Ldi of { reg : reg; byte : byte_sel; value : int }
  | Alu of { fn : alu_fn; rx : reg; ry : reg; dest : alu_dest }
  | Jmp of { cond : jmp_cond; target : int }
[@@deriving sexp, compare, equal]

(* Top-level Instruction *)
type instr =
  | Io of { bank : bank; delay_sideset : int; op : io_op }
  | Compute of { bank : bank; op : compute_op }
[@@deriving sexp, compare, equal]

module Encoding = struct
  let instr_width = 16

  (* Opcodes (3 bits) *)
  let op_wait = 0
  let op_in   = 1
  let op_out  = 2
  let op_set  = 3
  let op_mov  = 4
  let op_ldi  = 5
  let op_alu  = 6
  let op_jmp  = 7

  type 'a table =
    { name : string
    ; bits : int
    ; equal : 'a -> 'a -> bool
    ; codes : ('a * int) list
    }

  let to_int t x =
    match List.Assoc.find t.codes ~equal:t.equal x with
    | Some k -> k
    | None -> failwithf "%s: constructor has no code" t.name ()

  let of_int t k =
    match List.find t.codes ~f:(fun (_, k') -> k = k') with
    | Some (x, _) -> Ok x
    | None -> Or_error.errorf "%s: code %d is reserved" t.name k

  let check t ~all =
    List.iter all ~f:(fun x ->
      if List.count t.codes ~f:(fun (y, _) -> t.equal x y) <> 1
      then failwithf "%s: each constructor needs exactly 1 code" t.name ());
    let ks = List.map t.codes ~f:snd in
    if List.contains_dup ks ~compare:Int.compare
    then failwithf "%s: duplicate code" t.name ();
    List.iter ks ~f:(fun k ->
      if k < 0 || k >= 1 lsl t.bits
      then failwithf "%s: code %d does not fit in %d bits" t.name k t.bits ())

  let bank =
    { name = "bank"; bits = 1; equal = equal_bank
    ; codes = [ Bank0, 0; Bank1, 1 ] }

  let reg =
    { name = "reg"; bits = 2; equal = equal_reg
    ; codes = [ R0, 0; R1, 1; R2, 2; R3, 3 ] }

  let wait_type =
    { name = "wait_type"; bits = 3; equal = equal_wait_type
    ; codes = [ Pin_high, 0; Pin_low, 1; Pin_rising, 2; Pin_falling, 3
              ; Timer, 4; Fifo, 5; Event, 6 ] }               (* 7 spare *)

  let in_src =
    { name = "in_src"; bits = 3; equal = equal_in_src
    ; codes = [ In_pins, 0; Rx_channel, 1; In_nothing, 2 ] }

  let out_dst =
    { name = "out_dst"; bits = 3; equal = equal_out_dst
    ; codes = [ Out_pins, 0; Out_pindirs, 1; Tx_channel, 2; Out_nothing, 3 ] }

  let set_dst =
    { name = "set_dst"; bits = 2; equal = equal_set_dst
    ; codes = [ Set_pins, 0; Set_pindirs, 1; Set_events, 2 ] }

  let mov_dir =
    { name = "mov_dir"; bits = 1; equal = equal_mov_dir
    ; codes = [ From_reg, 0; To_reg, 1 ] }

  let fifo_tag =
    { name = "fifo_tag"; bits = 2; equal = equal_fifo_tag
    ; codes = [ Data, 0; End_of_message, 1; Header, 2; Status, 3 ] }

  let byte_sel =
    { name = "byte_sel"; bits = 1; equal = equal_byte_sel
    ; codes = [ Low_byte, 0; High_byte, 1 ] }

  let alu_fn =
    { name = "alu_fn"; bits = 3; equal = equal_alu_fn
    ; codes = [ Add, 0; Sub, 1; And, 2; Or, 3; Xor, 4; Shl, 5; Shr, 6; Copy, 7 ] }

  let alu_dest =
    { name = "alu_dest"; bits = 1; equal = equal_alu_dest
    ; codes = [ Write_rx, 0; Flags_only, 1 ] }

    let jmp_cond =
    { name = "jmp_cond"; bits = 4; equal = equal_jmp_cond
    ; codes = [ Always, 0; Call, 1; Return, 2; Z, 3; Not_z, 4; C, 5; Not_c, 6
              ; T, 7; A, 8; Jmp_pin_high, 9; Jmp_pin_low, 10; R1_dec_nz, 11
              ; R2_dec_nz, 12; Osr_empty, 13; Header_match, 14; Crc_good, 15 ] }

  let port =
    { name = "port"; bits = 5; equal = equal_port
    ; codes = [ Port_mem R0, 0; Port_mem R1, 1; Port_mem R2, 2; Port_mem R3, 3
              ; Port_fifo, 4; Port_isr, 5; Port_osr, 6; Port_timer, 7
              ; Port_timestamp, 8; Port_crc, 9; Port_status, 10
              ; Port_armed_reply, 11; Port_events, 12 ] }      (* 13-31 spare *)

  let () =
    check port      ~all:all_of_port;
    check bank      ~all:all_of_bank;
    check reg       ~all:all_of_reg;
    check wait_type ~all:all_of_wait_type;
    check in_src    ~all:all_of_in_src;
    check out_dst   ~all:all_of_out_dst;
    check set_dst   ~all:all_of_set_dst;
    check mov_dir   ~all:all_of_mov_dir;
    check fifo_tag  ~all:all_of_fifo_tag;
    check byte_sel  ~all:all_of_byte_sel;
    check alu_fn    ~all:all_of_alu_fn;
    check alu_dest  ~all:all_of_alu_dest;
    check jmp_cond  ~all:all_of_jmp_cond

  (* Bit positions: the only place they are written down. encode.ml, decode.ml (RTL)
     and the assembler read them from here. Fields are listed high to low in the
     order of docs/design.md section 5.3. *)
  module Layout = struct
    (* Width of each code table, taken before the field names below shadow them. *)
    let code_bits =
      [ "opcode", 3; "bank", bank.bits; "wait_type", wait_type.bits
      ; "in_src", in_src.bits; "out_dst", out_dst.bits; "set_dst", set_dst.bits
      ; "mov_dir", mov_dir.bits; "mov_reg", reg.bits; "mov_port", port.bits
      ; "mov_tag", fifo_tag.bits; "ldi_reg", reg.bits; "ldi_byte", byte_sel.bits
      ; "alu_fn", alu_fn.bits; "alu_rx", reg.bits; "alu_ry", reg.bits
      ; "alu_dest", alu_dest.bits
      ; "jmp_cond", jmp_cond.bits ]

    type field = { name : string; hi : int; lo : int } [@@deriving sexp_of]

    let field name hi lo = { name; hi; lo }
    let width f = f.hi - f.lo + 1
    let get f word = (word lsr f.lo) land ((1 lsl width f) - 1)

    let put f v =
      if v < 0 || v >= 1 lsl width f
      then failwithf "%s: %d does not fit in %d bits" f.name v (width f) ();
      v lsl f.lo

    let opcode        = field "opcode" 15 13
    let bank          = field "bank" 12 12

    (* I/O format *)
    let delay_sideset = field "delay_sideset" 11 7
    let wait_type     = field "wait_type" 6 4
    let wait_selector = field "wait_selector" 3 0
    let in_src        = field "in_src" 6 4
    let in_count      = field "in_count" 3 0      (* count - 1 *)
    let out_dst       = field "out_dst" 6 4
    let out_count     = field "out_count" 3 0     (* count - 1 *)
    let set_dst       = field "set_dst" 6 5
    let set_value     = field "set_value" 4 0

    (* Compute format *)
    let mov_dir       = field "mov_dir" 11 11
    let mov_reg       = field "mov_reg" 10 9
    let mov_port      = field "mov_port" 8 4
    let mov_tag       = field "mov_tag" 3 2
    let mov_spare     = field "mov_spare" 1 0
    let ldi_reg       = field "ldi_reg" 11 10
    let ldi_byte      = field "ldi_byte" 9 9
    let ldi_value     = field "ldi_value" 8 1
    let ldi_spare     = field "ldi_spare" 0 0
    let alu_fn        = field "alu_fn" 11 9
    let alu_rx        = field "alu_rx" 8 7
    let alu_ry        = field "alu_ry" 6 5
    let alu_dest      = field "alu_dest" 4 4
    let alu_spare     = field "alu_spare" 3 0
    let jmp_cond      = field "jmp_cond" 11 8
    let jmp_target    = field "jmp_target" 7 0

    (* Every field of each opcode. Spare fields must be 0 in a legal word. *)
    let formats =
      let io = [ opcode; bank; delay_sideset ] and compute = [ opcode; bank ] in
      [ op_wait, io @ [ wait_type; wait_selector ]
      ; op_in,   io @ [ in_src; in_count ]
      ; op_out,  io @ [ out_dst; out_count ]
      ; op_set,  io @ [ set_dst; set_value ]
      ; op_mov,  compute @ [ mov_dir; mov_reg; mov_port; mov_tag; mov_spare ]
      ; op_ldi,  compute @ [ ldi_reg; ldi_byte; ldi_value; ldi_spare ]
      ; op_alu,  compute @ [ alu_fn; alu_rx; alu_ry; alu_dest; alu_spare ]
      ; op_jmp,  compute @ [ jmp_cond; jmp_target ] ]

    (* Each format's fields cover all 16 bits exactly once, and each code table fits
       the field that holds it. *)
    let () =
      List.iter formats ~f:(fun (op, fields) ->
        let mask =
          List.fold fields ~init:0 ~f:(fun mask f ->
            let bits = ((1 lsl width f) - 1) lsl f.lo in
            if mask land bits <> 0 then failwithf "opcode %d: %s overlaps" op f.name ();
            mask lor bits)
        in
        if mask <> (1 lsl instr_width) - 1
        then failwithf "opcode %d: fields do not cover %d bits" op instr_width ());
      List.iter formats ~f:(fun (_, fields) ->
        List.iter fields ~f:(fun f ->
          match List.Assoc.find code_bits ~equal:String.equal f.name with
          | Some bits when bits <> width f ->
            failwithf "%s: field is %d bits, its code table %d" f.name (width f) bits ()
          | _ -> ()))
  end
end

(* Legal values of the integer fields, from the layout widths. *)
module Range = struct
  let max_of f = (1 lsl Encoding.Layout.width f) - 1
  let delay_sideset = 0, max_of Encoding.Layout.delay_sideset
  let wait_selector = 0, max_of Encoding.Layout.wait_selector
  let count = 1, max_of Encoding.Layout.in_count + 1     (* stored as count - 1 *)
  let set_value = 0, max_of Encoding.Layout.set_value
  let ldi_value = 0, max_of Encoding.Layout.ldi_value
  let jmp_target = 0, max_of Encoding.Layout.jmp_target
end

let validate instr =
  let in_range name (lo, hi) v =
    if v >= lo && v <= hi then Ok () else Or_error.errorf "%s %d is not in %d..%d" name v lo hi
  in
  Or_error.tag_s ~tag:[%sexp (instr : instr)]
    (match instr with
     | Io { delay_sideset; op; bank = _ } ->
       Or_error.all_unit
         [ in_range "delay_sideset" Range.delay_sideset delay_sideset
         ; (match op with
            | Wait { selector; _ } -> in_range "selector" Range.wait_selector selector
            | In { count; _ } | Out { count; _ } -> in_range "count" Range.count count
            | Set { value; _ } -> in_range "value" Range.set_value value) ]
     | Compute { op; bank = _ } ->
       (match op with
        | Mov _ | Alu _ -> Ok ()
        | Ldi { value; _ } -> in_range "value" Range.ldi_value value
        | Jmp { target; _ } -> in_range "target" Range.jmp_target target))

(* The canonical nop: copy r0 to itself. Changes nothing, flags included. *)
let nop = Compute { bank = Bank0; op = Alu { fn = Copy; rx = R0; ry = R0; dest = Write_rx } }
