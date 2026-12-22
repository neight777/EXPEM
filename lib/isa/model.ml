(* Reference model (golden reference).
   Plan: board 3 and 19, roadmap step 1.

   Plain-OCaml model of the core, exact per thread slot. Every core test compares the
   RTL with it (rule 2 of section 22).

   Layers:
   - [step]: 1 thread executes 1 decoded instruction in its slot. Registers, flags, PC,
     link and shift registers are per-thread state ([Context]). Data memory is separate
     ([Data_mem]): it is shared SRAM, reached only by MOV, and the register in a
     [Port_mem r] port is only the address.
   - [Machine]: the slot table picks the thread for each cycle; fetch reads the
     instruction memory and decodes with Encode.of_word.

   The I/O world (pins, FIFOs, timers, events) is outside the model. The test bench
   describes what a thread sees this slot with an [Io_view.t], and the model returns
   what the thread does as a list of [Effect.t]. Compute instructions (ALU, LDI, MOV
   to registers and data memory, JMP, call and return: roadmap step 4) are exact. The
   I/O instructions (step 7) follow docs/design.md but depend on the I/O unit, which
   does not exist yet.

   Choices that docs/design.md leaves open. Each is a default until the design says
   otherwise; change it here and in the RTL together:
   - Data memory: the address is the full register value. An address at or past
     [data_mem_words] reads 0 and a write there is dropped (no wrap), so a thread
     cannot reach FIFO storage. [data_mem_words] = 0 is allowed.
   - ALU: rx := rx op ry; with dest = Flags_only the flags change but rx does not
     (compare = sub, flags only). Add: C = carry out. Sub: C = no borrow (rx >= ry).
     And/Or/Xor: C unchanged. Shl/Shr: amount = ry land 15, C = the last bit shifted
     out, unchanged when the amount is 0. Z is set from the result by every function
     except Copy. Copy (rx := ry) changes no flags, so copy r0, r0 is a nop.
   - JMP r1--/r2--: decrement (wrapping), then jump if the new value is not 0. Flags
     unchanged. Call: link := pc + 1. Return ignores the target field.
   - PC wraps at 256.
   - Delay or side-set: side-set is the top [sideset_bits] bits of the field, delay the
     rest. Both apply when the instruction retires (not while it stalls); the delay is
     counted in the thread's own slots.
   - Bank: every instruction sets the context's active bank, also when it stalls.
   - WAIT: ready -> retire and clear T. Not ready but timed out -> retire and set T.
     Otherwise stall.
   - Shift registers: IN shifts the ISR left and puts the new bits at the bottom. OUT
     takes the low bits of the OSR and shifts it right. Bit order on the wire is the
     frame format's job (I/O unit). MOV rX <- ISR reads the low 16 bits and clears the
     ISR. MOV OSR <- rX loads 16 bits. "OSR empty" = no loaded bits left.
   - Flag A: set when the view reports a readback difference; only reset clears it.
   - An illegal word (Encode.of_word fails) does not retire: the thread stays at that
     PC. *)

open! Core
open Spec

let mask_of_width w = (1 lsl w) - 1
let reg_mask = mask_of_width Params.reg_width
let shift_mask = mask_of_width Params.shift_reg_width
let pc_mask = Params.imem_words - 1
let next_pc pc = (pc + 1) land pc_mask

module Flags = struct
  type t =
    { z : bool
    ; c : bool
    ; t : bool
    ; a : bool
    }
  [@@deriving sexp, equal]

  let clear = { z = false; c = false; t = false; a = false }
end

module Regs = struct
  type t =
    { r0 : int
    ; r1 : int
    ; r2 : int
    ; r3 : int
    }
  [@@deriving sexp, equal]

  let zero = { r0 = 0; r1 = 0; r2 = 0; r3 = 0 }

  let get t = function
    | R0 -> t.r0
    | R1 -> t.r1
    | R2 -> t.r2
    | R3 -> t.r3
  ;;

  let set t r v =
    let v = v land reg_mask in
    match r with
    | R0 -> { t with r0 = v }
    | R1 -> { t with r1 = v }
    | R2 -> { t with r2 = v }
    | R3 -> { t with r3 = v }
  ;;
end

module Context = struct
  type t =
    { pc : int
    ; regs : Regs.t
    ; isr : int
    ; osr : int
    ; osr_bits : int (** Loaded bits not yet shifted out. *)
    ; link : int
    ; flags : Flags.t
    ; bank : bank
    ; delay : int (** Own slots still to skip. *)
    }
  [@@deriving sexp, equal]

  (* Thread start state from the config image: start address and preloaded r0-r3. *)
  let create ?(regs = Regs.zero) ~start () =
    { pc = start land pc_mask
    ; regs
    ; isr = 0
    ; osr = 0
    ; osr_bits = 0
    ; link = 0
    ; flags = Flags.clear
    ; bank = Bank0
    ; delay = 0
    }
  ;;
end

module Config = struct
  type t =
    { sideset_bits : int (** 0 to 3, from the thread's configuration. *)
    ; data_mem_words : int
    }
  [@@deriving sexp]

  let default = { sideset_bits = 0; data_mem_words = Params.data_mem_words }
end

(* The data-memory region of the data SRAM. Shared by all threads. *)
module Data_mem = struct
  type t = int array [@@deriving sexp_of]

  let create ~words = Array.create ~len:words 0
  let in_range t addr = addr >= 0 && addr < Array.length t
  let read t addr = if in_range t addr then t.(addr) else 0
  let write t addr v = if in_range t addr then t.(addr) <- v land reg_mask
end

(* What 1 thread sees from the I/O world in its slot. *)
module Io_view = struct
  type t =
    { wait_ready : wait_type -> selector:int -> bool
    ; wait_timed_out : bool
    ; in_bits : in_src -> count:int -> int option (** None: no data yet, stall. *)
    ; out_ready : out_dst -> bool
    ; port_read : port -> int option
    (** Ports other than data memory, ISR and OSR. None: stall. *)
    ; port_write_ready : port -> bool
    ; jmp_pin : bool
    ; header_match : bool
    ; crc_good : bool
    ; arb_lost : bool
    }

  (* No I/O unit: nothing is ready, so I/O instructions stall. Enough for programs
     that use only compute instructions and data memory (roadmap step 4). *)
  let none =
    { wait_ready = (fun _ ~selector:_ -> false)
    ; wait_timed_out = false
    ; in_bits = (fun _ ~count:_ -> None)
    ; out_ready = (fun _ -> false)
    ; port_read = (fun _ -> None)
    ; port_write_ready = (fun _ -> false)
    ; jmp_pin = false
    ; header_match = false
    ; crc_good = false
    ; arb_lost = false
    }
  ;;
end

(* What 1 thread does to the world outside its context. *)
module Effect = struct
  type t =
    | Side_set of
        { value : int
        ; count : int
        }
    | In of
        { src : in_src
        ; count : int
        ; bits : int
        }
    | Out of
        { dst : out_dst
        ; count : int
        ; bits : int
        }
    | Set of
        { dst : set_dst
        ; value : int
        }
    | Port_read of { port : port } (** For example, pops the RX FIFO. *)
    | Port_write of
        { port : port
        ; tag : fifo_tag
        ; data : int
        }
    | Mem_read of
        { addr : int
        ; data : int
        }
    | Mem_write of
        { addr : int
        ; data : int
        }
  [@@deriving sexp, equal]
end

module Outcome = struct
  type t =
    | Retired
    | Stalled (** Same instruction again in the thread's next slot. *)
    | Delayed (** Skipped: delay from an earlier instruction. *)
    | Illegal
  [@@deriving sexp, equal]
end

let alu fn ~x ~y (flags : Flags.t) =
  let shifted_out n bit = if n = 0 then flags.c else (x lsr bit) land 1 = 1 in
  let arith result c =
    let result = result land reg_mask in
    result, { flags with z = result = 0; c }
  in
  match (fn : alu_fn) with
  | Copy -> y, flags
  | Add -> arith (x + y) (x + y > reg_mask)
  | Sub -> arith (x - y) (x >= y)
  | And -> arith (x land y) flags.c
  | Or -> arith (x lor y) flags.c
  | Xor -> arith (x lxor y) flags.c
  | Shl ->
    let n = y land 15 in
    arith (x lsl n) (shifted_out n (Params.reg_width - n))
  | Shr ->
    let n = y land 15 in
    arith (x lsr n) (shifted_out n (n - 1))
;;

let step (config : Config.t) (c : Context.t) (mem : Data_mem.t) (io : Io_view.t) instr
  : Context.t * Effect.t list * Outcome.t
  =
  if c.delay > 0
  then { c with delay = c.delay - 1 }, [], Delayed
  else (
    let bank =
      match instr with
      | Io { bank; _ } | Compute { bank; _ } -> bank
    in
    let c = { c with bank; flags = { c.flags with a = c.flags.a || io.arb_lost } } in
    let stall = c, [], Outcome.Stalled in
    let retire ?(pc = next_pc c.pc) (c' : Context.t) effects =
      { c' with pc }, effects, Outcome.Retired
    in
    let get = Regs.get c.regs in
    let set_reg r v = { c with regs = Regs.set c.regs r v } in
    match instr with
    | Io { delay_sideset; op; bank = _ } ->
      let delay_bits = 5 - config.sideset_bits in
      let finish (c' : Context.t) effects =
        let side =
          if config.sideset_bits = 0
          then []
          else
            [ Effect.Side_set
                { value = delay_sideset lsr delay_bits; count = config.sideset_bits }
            ]
        in
        retire { c' with delay = delay_sideset land mask_of_width delay_bits } (side @ effects)
      in
      (match op with
       | Wait { kind; selector } ->
         if io.wait_ready kind ~selector
         then finish { c with flags = { c.flags with t = false } } []
         else if io.wait_timed_out
         then finish { c with flags = { c.flags with t = true } } []
         else stall
       | In { src; count } ->
         let bits =
           match src with
           | In_nothing -> Some 0
           | In_pins | Rx_channel -> io.in_bits src ~count
         in
         (match bits with
          | None -> stall
          | Some bits ->
            let bits = bits land mask_of_width count in
            let isr = ((c.isr lsl count) lor bits) land shift_mask in
            finish
              { c with isr }
              (match src with
               | In_nothing -> []
               | In_pins | Rx_channel -> [ Effect.In { src; count; bits } ]))
       | Out { dst; count } ->
         let ready =
           match dst with
           | Out_nothing -> true
           | Out_pins | Out_pindirs | Tx_channel -> io.out_ready dst
         in
         if not ready
         then stall
         else (
           let bits = c.osr land mask_of_width count in
           let c' =
             { c with osr = c.osr lsr count; osr_bits = Int.max 0 (c.osr_bits - count) }
           in
           finish
             c'
             (match dst with
              | Out_nothing -> []
              | Out_pins | Out_pindirs | Tx_channel -> [ Effect.Out { dst; count; bits } ]))
       | Set { dst; value } -> finish c [ Effect.Set { dst; value } ])
    | Compute { op; bank = _ } ->
      (match op with
       | Mov { dir; reg; port; tag } ->
         (match port, dir with
          | Port_mem a, To_reg ->
            let addr = get a in
            let data = Data_mem.read mem addr in
            retire (set_reg reg data) [ Effect.Mem_read { addr; data } ]
          | Port_mem a, From_reg ->
            let addr = get a
            and data = get reg in
            Data_mem.write mem addr data;
            retire c [ Effect.Mem_write { addr; data } ]
          | Port_isr, To_reg -> retire { (set_reg reg c.isr) with isr = 0 } []
          | Port_isr, From_reg -> retire { c with isr = get reg } []
          | Port_osr, To_reg -> retire (set_reg reg c.osr) []
          | Port_osr, From_reg ->
            retire { c with osr = get reg; osr_bits = Params.reg_width } []
          | ( ( Port_fifo | Port_timer | Port_timestamp | Port_crc | Port_status
              | Port_armed_reply | Port_events )
            , To_reg ) ->
            (match io.port_read port with
             | None -> stall
             | Some data -> retire (set_reg reg data) [ Effect.Port_read { port } ])
          | ( ( Port_fifo | Port_timer | Port_timestamp | Port_crc | Port_status
              | Port_armed_reply | Port_events )
            , From_reg ) ->
            if io.port_write_ready port
            then retire c [ Effect.Port_write { port; tag; data = get reg } ]
            else stall)
       | Ldi { reg; byte; value } ->
         let old = get reg in
         let v =
           match byte with
           | Low_byte -> old land 0xFF00 lor value
           | High_byte -> (value lsl 8) lor (old land 0x00FF)
         in
         retire (set_reg reg v) []
       | Alu { fn; rx; ry; dest } ->
         let result, flags = alu fn ~x:(get rx) ~y:(get ry) c.flags in
         (match dest with
          | Write_rx -> retire { (set_reg rx result) with flags } []
          | Flags_only -> retire { c with flags } [])
       | Jmp { cond; target } ->
         let jump_if b c' = if b then retire ~pc:target c' [] else retire c' [] in
         let dec_nz r =
           let v = (get r - 1) land reg_mask in
           jump_if (v <> 0) (set_reg r v)
         in
         (match cond with
          | Always -> jump_if true c
          | Call -> retire ~pc:target { c with link = next_pc c.pc } []
          | Return -> retire ~pc:c.link c []
          | Z -> jump_if c.flags.z c
          | Not_z -> jump_if (not c.flags.z) c
          | C -> jump_if c.flags.c c
          | Not_c -> jump_if (not c.flags.c) c
          | T -> jump_if c.flags.t c
          | A -> jump_if c.flags.a c
          | Jmp_pin_high -> jump_if io.jmp_pin c
          | Jmp_pin_low -> jump_if (not io.jmp_pin) c
          | R1_dec_nz -> dec_nz R1
          | R2_dec_nz -> dec_nz R2
          | Osr_empty -> jump_if (c.osr_bits = 0) c
          | Header_match -> jump_if io.header_match c
          | Crc_good -> jump_if io.crc_good c)))
;;

module Slot_table = struct
  (* Entry i is the thread that owns slot i, or None. *)
  type t = int option array [@@deriving sexp]

  (* The rules of docs/design.md section 4: 16 slots, 1 to 4 per thread, the slots of
     1 thread at least 4 apart (counting around the end of the table). *)
  let validate (t : t) =
    let open Or_error.Let_syntax in
    let%bind () =
      if Array.length t = Params.slots
      then Ok ()
      else Or_error.errorf "slot table has %d entries, not %d" (Array.length t) Params.slots
    in
    List.init Params.threads ~f:Fn.id
    |> List.map ~f:(fun thread ->
      let slots =
        Array.filter_mapi t ~f:(fun i owner ->
          Option.some_if ([%equal: int option] owner (Some thread)) i)
        |> Array.to_list
      in
      let n = List.length slots in
      if n > Params.max_slots_per_thread
      then Or_error.errorf "thread %d has %d slots, at most %d" thread n
             Params.max_slots_per_thread
      else (
        let gaps =
          match slots with
          | [] | [ _ ] -> []
          | first :: _ ->
            List.zip_exn slots (List.tl_exn slots @ [ first + Params.slots ])
            |> List.map ~f:(fun (a, b) -> b - a)
        in
        if List.exists gaps ~f:(fun g -> g < Params.min_slot_spacing)
        then Or_error.errorf "thread %d: slots %s are less than %d apart" thread
               (List.to_string slots ~f:Int.to_string) Params.min_slot_spacing
        else Ok ()))
    |> List.append
         (Array.to_list t
          |> List.filter_map ~f:Fn.id
          |> List.filter ~f:(fun th -> th < 0 || th >= Params.threads)
          |> List.map ~f:(Or_error.errorf "slot table names thread %d"))
    |> Or_error.all_unit
  ;;
end

module Machine = struct
  type t =
    { config : Config.t
    ; imem : int array
    ; slot_table : Slot_table.t
    ; threads : Context.t array
    ; data_mem : Data_mem.t
    ; mutable slot : int
    }

  type event =
    { slot : int
    ; thread : int
    ; pc : int
    ; instr : instr option (** None: illegal word. *)
    ; outcome : Outcome.t
    ; effects : Effect.t list
    ; context : Context.t (** After the step. *)
    }
  [@@deriving sexp_of]

  (* [threads] gives each thread's start state; a thread with no slots never runs. *)
  let create ?(config = Config.default) ~imem ~slot_table ~threads () =
    Or_error.ok_exn (Slot_table.validate slot_table);
    if Array.length imem > Params.imem_words
    then raise_s [%message "program larger than instruction memory" (Array.length imem : int)];
    if Array.length threads <> Params.threads
    then raise_s [%message "need 1 context per thread" (Array.length threads : int)];
    { config
    ; imem = Array.init Params.imem_words ~f:(fun i -> if i < Array.length imem then imem.(i) else 0)
    ; slot_table
    ; threads = Array.copy threads
    ; data_mem = Data_mem.create ~words:config.data_mem_words
    ; slot = 0
    }
  ;;

  (* 1 clock cycle: the thread that owns this slot executes 1 step. *)
  let cycle ?(io = fun ~thread:_ -> Io_view.none) (t : t) =
    let slot = t.slot in
    t.slot <- (slot + 1) % Params.slots;
    Option.map t.slot_table.(slot) ~f:(fun thread ->
      let c = t.threads.(thread) in
      let instr = Encode.of_word t.imem.(c.pc) |> Result.ok in
      let c', effects, outcome =
        match instr with
        | None when c.delay = 0 -> c, [], Outcome.Illegal
        | None -> { c with delay = c.delay - 1 }, [], Outcome.Delayed
        | Some instr -> step t.config c t.data_mem (io ~thread) instr
      in
      t.threads.(thread) <- c';
      { slot; thread; pc = c.pc; instr; outcome; effects; context = c' })
  ;;
end
