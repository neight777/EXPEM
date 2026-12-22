(* Configuration register map: the single source of truth.
   Plan: board 9 (config image table), roadmap step 3.

   Slot table, thread start addresses and initial registers, pin config and roles,
   frame formats A/B, common and full-unit block modes, host link, FIFO routing,
   data SRAM map. The RTL (registers.ml) and the assembler's config image both use it.

   {2 Addressing}

   The host link writes 16-bit words. A configuration write carries a thread number
   (3 bits) and an address (16 bits), as in the transfer header of docs/design.md
   section 8.
   - Thread block, addresses 0x0000-0x7FFF: 1 copy per thread; the header's thread
     number picks the copy. The I/O unit of thread i is unit i, so its settings are
     here too. A config image for 1 protocol instance therefore does not depend on
     which thread runs it.
   - Chip block, addresses 0x8000-0xFFFF: 1 copy; the thread number is ignored.

   Addresses are given out in the order the registers are declared below. A register
   with [count] > 1 is an array of words (slot table entries, pins).

   {2 Area}

   Every stored field bit is a flip-flop, so fields are as narrow as the design
   allows, and a word stores only the bits its fields use. [Window] registers store
   nothing: a host write goes straight to the block that owns the state. The initial
   thread registers are a window into the thread context (r0-r3), which saves
   8 x 4 x 16 = 512 flip-flops over keeping a copy here. [stored_bits] gives the total.

   {2 Not here yet}

   Fields whose widths depend on blocks that are not designed yet are added in their
   roadmap step: timebase dividers, sample delay, filter, config bank B, WAIT timeout
   (step 7); target mode, auto control outputs, gap and break, header matcher (8);
   pulse and pin-pair coders (10); CRC, stuffing, line coder, DPLL, armed response
   (11); split-bidir pairs and clock-capable inputs (6); extra host-link lane pins (2). *)

open! Core

type scope =
  | Chip
  | Thread
[@@deriving sexp, equal]

type storage =
  | Stored
  | Window (** No flip-flops here: the write goes to the owning block. *)
[@@deriving sexp, equal]

type field =
  { reg_name : string
  ; name : string
  ; lo : int (** Bit offset in the word. *)
  ; width : int
  ; reset : int
  ; doc : string
  }
[@@deriving sexp_of]

type reg =
  { name : string
  ; scope : scope
  ; storage : storage
  ; count : int
  ; base : int
  ; mutable fields : field list (** Low bit first. *)
  ; doc : string
  }
[@@deriving sexp_of]

let word_bits = 16
let thread_block_base = 0x0000
let chip_block_base = 0x8000
let block_size = 0x8000

(* Declaration helpers. Registers get consecutive addresses in their block, fields
   consecutive bits in their word. The checks at the end of this file catch overflow. *)
let all_regs : reg list ref = ref []
let next_thread_addr = ref thread_block_base
let next_chip_addr = ref chip_block_base

let reg ?(storage = Stored) ?(count = 1) ~doc scope name =
  let next =
    match scope with
    | Thread -> next_thread_addr
    | Chip -> next_chip_addr
  in
  let r = { name; scope; storage; count; base = !next; fields = []; doc } in
  next := !next + count;
  all_regs := r :: !all_regs;
  r
;;

let field ?(reset = 0) ~doc (r : reg) name width =
  let lo = List.sum (module Int) r.fields ~f:(fun f -> f.width) in
  let f = { reg_name = r.name; name; lo; width; reset; doc } in
  r.fields <- r.fields @ [ f ];
  f
;;

let pin_bits = Int.ceil_log2 Params.pins
let thread_bits = Int.ceil_log2 Params.threads
let sram_addr_bits = Int.ceil_log2 Params.data_sram_words

(* ---------------------------------------------------------------- Thread block *)

module Thread_regs = struct
  let ctrl = reg Thread "thread_ctrl" ~doc:"Thread enable, start address, side-set split"

  let enable =
    field ctrl "enable" 1 ~doc:"1: the thread runs in its slots. 0: stopped, I/O unit off"
  ;;

  let start =
    field ctrl "start" (Int.ceil_log2 Params.imem_words) ~doc:"Start address (PC after reset)"
  ;;

  let sideset_bits =
    field ctrl "sideset_bits" 2 ~doc:"Side-set bits in the delay/side-set field (0-3)"
  ;;

  let init_regs =
    reg
      Thread
      "init_regs"
      ~storage:Window
      ~count:Params.registers
      ~doc:"Writes r0-r3 of the thread context directly (preloads). Index = register"
  ;;

  let init_value = field init_regs "value" Params.reg_width ~doc:"Register value"

  (* Pin roles: groups of consecutive pins, base + count (docs/design.md section 7). *)
  let pins_out = reg Thread "pins_out" ~doc:"OUT pin group"
  let out_base = field pins_out "base" pin_bits ~doc:"First pin"
  let out_count = field pins_out "count" 5 ~doc:"Pins (0-16): OUT drives up to 16 at once"
  let pins_in = reg Thread "pins_in" ~doc:"IN pin group; also the WAIT pin selector base"
  let in_base = field pins_in "base" pin_bits ~doc:"First pin"
  let in_count = field pins_in "count" 5 ~doc:"Pins (0-16)"
  let pins_set = reg Thread "pins_set" ~doc:"SET pin group"
  let set_base = field pins_set "base" pin_bits ~doc:"First pin"
  let set_count = field pins_set "count" 3 ~doc:"Pins (0-5): SET writes a 5-bit value"
  let pins_misc = reg Thread "pins_misc" ~doc:"Side-set group base and the JMP pin"

  let sideset_base =
    field pins_misc "sideset_base" pin_bits ~doc:"First side-set pin; count = sideset_bits"
  ;;

  let jmp_pin = field pins_misc "jmp_pin" pin_bits ~doc:"Pin tested by JMP pin high/low"

  (* FIFOs: routing and automatic moves (docs/design.md sections 6.2, 9.2). *)
  let fifo_ctrl = reg Thread "fifo_ctrl" ~doc:"FIFO routing, autopull, autopush"

  let tx_from_thread =
    field fifo_ctrl "tx_from_thread" 1 ~doc:"TX FIFO input: 0 host link, 1 another thread"
  ;;

  let tx_src_thread =
    field fifo_ctrl "tx_src_thread" thread_bits ~doc:"The thread whose RX output feeds TX"
  ;;

  let autopull = field fifo_ctrl "autopull" 1 ~doc:"TX channel takes frames from the FIFO"
  let autopush = field fifo_ctrl "autopush" 1 ~doc:"RX channel puts frames into the FIFO"

  (* Frame format, bank A (docs/design.md sections 6.2 and 11.1). *)
  let frame0 = reg Thread "frame0" ~doc:"Frame format: start, data, parity, stop"

  let frame_enable =
    field frame0 "enable" 1 ~doc:"0: raw mode (frame off), the program controls each bit"
  ;;

  let start_bits = field frame0 "start_bits" 2 ~doc:"Start bits (0-3)"
  let start_level = field frame0 "start_level" 1 ~doc:"Start bit level"
  let data_bits_m1 = field frame0 "data_bits_m1" 5 ~doc:"Data bits - 1 (1-32 bits)"
  let msb_first = field frame0 "msb_first" 1 ~doc:"0: LSB first, 1: MSB first"

  let parity =
    field frame0 "parity" 3 ~doc:"0 none, 1 even, 2 odd, 3 mark, 4 space (5-7 reserved)"
  ;;

  let stop_bits = field frame0 "stop_bits" 2 ~doc:"Stop bits (0-3)"
  let frame1 = reg Thread "frame1" ~doc:"Frame format: ACK, levels, lanes, clock mode"
  let ack = field frame1 "ack" 2 ~doc:"ACK slot: 0 none, 1 read, 2 drive (3 reserved)"
  let invert = field frame1 "invert" 1 ~doc:"Invert data"
  let idle_level = field frame1 "idle_level" 1 ~doc:"Line level between frames"

  let lanes =
    field frame1 "lanes" 2 ~doc:"0: 1 lane, 1: 2, 2: 4, 3: 8 (unit 0 only)"
  ;;

  let ddr = field frame1 "ddr" 1 ~doc:"Change and sample on both clock edges"

  let clock_mode =
    field frame1 "clock_mode" 2 ~doc:"0 timer (async), 1 drive a clock, 2 follow a clock"
  ;;

  let cpol = field frame1 "cpol" 1 ~doc:"Clock polarity (SPI CPOL)"
  let cpha = field frame1 "cpha" 1 ~doc:"Clock phase (SPI CPHA)"
end

(* ------------------------------------------------------------------ Chip block *)

module Chip_regs = struct
  let slot = reg Chip "slot" ~count:Params.slots ~doc:"Slot table; index = slot"
  let slot_valid = field slot "valid" 1 ~doc:"0: the slot is empty"
  let slot_thread = field slot "thread" thread_bits ~doc:"The thread that owns the slot"

  (* Pins. Each kind stores only the fields it can use. *)
  let pin_in =
    reg Chip "pin_in" ~count:Params.pins_in ~doc:"Input pins 0-7; index = pin"
  ;;

  let in_invert = field pin_in "invert_in" 1 ~doc:"Invert the input"
  let in_filter = field pin_in "filter" 2 ~doc:"0 off, 1 debounce, 2 majority of 3"
  let in_edges = field pin_in "edges" 2 ~doc:"Edge events: 0 none, 1 rising, 2 falling, 3 both"

  let pin_out =
    reg Chip "pin_out" ~count:Params.pins_out ~doc:"Output pins 8-15; index = pin - 8"
  ;;

  let out_drive =
    field pin_out "drive" 2 ~doc:"0 off, 1 push-pull, 2 open-drain, 3 open-source"
  ;;

  let out_invert = field pin_out "invert_out" 1 ~doc:"Invert the output"
  let out_idle = field pin_out "idle_level" 1 ~doc:"Level while the owner is stopped"
  let out_owner = field pin_out "owner" thread_bits ~doc:"The only thread that drives it"
  let out_ddr = field pin_out "ddr" 1 ~doc:"Change on both clock edges"

  let pin_bidir =
    reg Chip "pin_bidir" ~count:Params.pins_bidir ~doc:"Bidir pins 16-23; index = pin - 16"
  ;;

  let bidir_invert_in = field pin_bidir "invert_in" 1 ~doc:"Invert the input"
  let bidir_filter = field pin_bidir "filter" 2 ~doc:"0 off, 1 debounce, 2 majority of 3"
  let bidir_edges = field pin_bidir "edges" 2 ~doc:"0 none, 1 rising, 2 falling, 3 both"

  let bidir_drive =
    field pin_bidir "drive" 2 ~doc:"0 off, 1 push-pull, 2 open-drain, 3 open-source"
  ;;

  let bidir_invert_out = field pin_bidir "invert_out" 1 ~doc:"Invert the output"
  let bidir_idle = field pin_bidir "idle_level" 1 ~doc:"Level while the owner is stopped"
  let bidir_owner = field pin_bidir "owner" thread_bits ~doc:"The only thread that drives it"
  let bidir_ddr = field pin_bidir "ddr" 1 ~doc:"Change and sample on both clock edges"
  let pin_common = reg Chip "pin_common" ~doc:"Settings shared by all pins"

  let debounce_ticks =
    field pin_common "debounce_ticks" 4 ~doc:"Debounce filter length in ticks"
  ;;

  (* Data SRAM map (docs/design.md section 10). Placeholder widths until step 9. *)
  let data_mem_at = reg Chip "data_mem_base" ~doc:"Data memory region: start"

  let data_mem_base =
    field data_mem_at "base" sram_addr_bits ~doc:"First data SRAM word of data memory"
  ;;

  let data_mem_size = reg Chip "data_mem_size" ~doc:"Data memory region: size"

  let data_mem_words =
    field
      data_mem_size
      "words"
      (sram_addr_bits + 1)
      ~reset:0
      ~doc:"Data memory size in words (0: none). [rY] past it reads 0"
  ;;

  let fifo_map =
    reg
      Chip
      "fifo_map"
      ~count:(2 * Params.threads)
      ~doc:"FIFO storage; index = 2 x thread + (0 TX, 1 RX)"
  ;;

  let fifo_base = field fifo_map "base" sram_addr_bits ~doc:"First data SRAM word"

  let fifo_size_log2 =
    field fifo_map "size_log2" 4 ~doc:"0: only the 2-word buffer; n: 2^n words in SRAM"
  ;;

  let hostlink = reg Chip "hostlink" ~doc:"Host link expansion and attention pin"
  let lanes_in = field hostlink "lanes_in" 2 ~doc:"0: 1 lane, 1: 2, 2: 4"
  let lanes_out = field hostlink "lanes_out" 2 ~doc:"0: 1 lane, 1: 2, 2: 4"
  let attention_enable = field hostlink "attention_enable" 1 ~doc:"Drive the attention pin"
  let attention_pin = field hostlink "attention_pin" pin_bits ~doc:"Attention output pin"
end

let all = List.rev !all_regs

(* Flip-flops this map costs in registers.ml. *)
let stored_bits_of (r : reg) =
  match r.storage with
  | Window -> 0
  | Stored ->
    let copies =
      match r.scope with
      | Thread -> Params.threads
      | Chip -> 1
    in
    r.count * copies * List.sum (module Int) r.fields ~f:(fun f -> f.width)
;;

let stored_bits = List.sum (module Int) all ~f:stored_bits_of

let address (f : field) ~index =
  let r = List.find_exn all ~f:(fun r -> String.equal r.name f.reg_name) in
  if index < 0 || index >= r.count
  then raise_s [%message "index out of range" (f.reg_name : string) (index : int)];
  r.base + index
;;

let reg_of (f : field) = List.find_exn all ~f:(fun r -> String.equal r.name f.reg_name)

let () =
  let fail = raise_s in
  if List.contains_dup all ~compare:(fun (a : reg) b -> String.compare a.name b.name)
  then fail [%message "duplicate register name"];
  if !next_thread_addr > thread_block_base + block_size
     || !next_chip_addr > chip_block_base + block_size
  then fail [%message "register block overflow"];
  List.iter all ~f:(fun r ->
    let used = List.sum (module Int) r.fields ~f:(fun f -> f.width) in
    if List.is_empty r.fields then fail [%message "register has no fields" r.name];
    if used > word_bits then fail [%message "fields exceed 16 bits" r.name (used : int)];
    if List.contains_dup r.fields ~compare:(fun (a : field) b -> String.compare a.name b.name)
    then fail [%message "duplicate field name" r.name];
    List.iter r.fields ~f:(fun f ->
      if f.reset < 0 || f.reset >= 1 lsl f.width
      then fail [%message "reset value does not fit" r.name f.name]))
;;

(* {2 Config image}

   What the assembler produces and the host writes: a value for each field, starting
   from the reset values, turned into host-link writes. *)
module Image = struct
  type write =
    { thread : int (** Ignored by the chip block; 0 there. *)
    ; address : int
    ; data : int
    }
  [@@deriving sexp, equal, compare]

  (* Key: (thread, address) -> word *)
  type t = { words : (int * int, int) Hashtbl.Poly.t }

  let create () = { words = Hashtbl.Poly.create () }

  let reset_word (r : reg) =
    List.fold r.fields ~init:0 ~f:(fun w f -> w lor (f.reset lsl f.lo))
  ;;

  let key (f : field) ~thread ~index =
    let r = reg_of f in
    let thread =
      match r.scope, thread with
      | Chip, None -> 0
      | Thread, Some t when t >= 0 && t < Params.threads -> t
      | Chip, Some _ -> raise_s [%message "chip register takes no thread" f.reg_name]
      | Thread, _ -> raise_s [%message "thread register needs a thread 0-7" f.reg_name]
    in
    r, (thread, address f ~index)
  ;;

  let set t ?thread ?(index = 0) (f : field) v =
    if v < 0 || v >= 1 lsl f.width
    then raise_s [%message "value does not fit" f.reg_name f.name (v : int) (f.width : int)];
    let r, k = key f ~thread ~index in
    let old = Hashtbl.find t.words k |> Option.value ~default:(reset_word r) in
    let mask = ((1 lsl f.width) - 1) lsl f.lo in
    Hashtbl.set t.words ~key:k ~data:(old land lnot mask lor (v lsl f.lo))
  ;;

  let get t ?thread ?(index = 0) (f : field) =
    let r, k = key f ~thread ~index in
    let w = Hashtbl.find t.words k |> Option.value ~default:(reset_word r) in
    (w lsr f.lo) land ((1 lsl f.width) - 1)
  ;;

  (* 1 write per word that was set, in address order. *)
  let writes t =
    Hashtbl.to_alist t.words
    |> List.map ~f:(fun ((thread, address), data) -> { thread; address; data })
    |> List.sort ~compare:compare_write
  ;;
end
