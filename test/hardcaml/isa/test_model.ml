(* Reference model tests (roadmap step 1). Each test runs a short program and prints
   the state the model ends in, so the model's semantics are written down here as
   examples. The open choices they show are listed at the top of lib/isa/model.ml. *)

open! Core
open EXPEM.Isa
open Spec
module M = Model

(* Instruction helpers *)
let c op = Compute { bank = Bank0; op }
let ldi reg byte value = c (Ldi { reg; byte; value })
let ldi16 reg v = [ ldi reg Low_byte (v land 0xFF); ldi reg High_byte (v lsr 8) ]
let alu fn rx ry = c (Alu { fn; rx; ry; dest = Write_rx })
let compare_ rx ry = c (Alu { fn = Sub; rx; ry; dest = Flags_only })
let jmp cond target = c (Jmp { cond; target })
let mov dir reg port = c (Mov { dir; reg; port; tag = Data })
let halt pc = jmp Always pc

(* Thread 0 owns slot 0, so it runs every 16 cycles; [run] counts its steps. *)
let slot_table = Array.init 16 ~f:(fun i -> Option.some_if (i = 0) 0)

let machine ?config ?(regs = M.Regs.zero) prog =
  M.Machine.create
    ?config
    ~imem:(Array.of_list (List.map prog ~f:Encode.to_word))
    ~slot_table
    ~threads:
      (Array.init 8 ~f:(fun th ->
         M.Context.create ~regs:(if th = 0 then regs else M.Regs.zero) ~start:0 ()))
    ()
;;

let run ?io ?(show = false) m ~steps =
  let n = ref 0 in
  while !n < steps do
    match M.Machine.cycle ?io m with
    | None -> ()
    | Some e ->
      incr n;
      if show
      then
        print_s
          [%message
            ""
              ~pc:(e.pc : int)
              ~_:(e.outcome : M.Outcome.t)
              ~effects:(e.effects : M.Effect.t list)]
  done
;;

let ctx (m : M.Machine.t) = m.threads.(0)
let show_regs m = print_s [%sexp ((ctx m).regs : M.Regs.t)]
let show_flags m = print_s [%sexp ((ctx m).flags : M.Flags.t)]

let%expect_test "LDI builds a 16-bit constant in 2 instructions" =
  let m = machine (ldi16 R2 0xBEEF @ [ halt 2 ]) in
  run m ~steps:2;
  printf "r2 = 0x%04x\n" (ctx m).regs.r2;
  [%expect {| r2 = 0xbeef |}]
;;

let%expect_test "ALU results and flags" =
  let case name fn x y =
    let m = machine (ldi16 R0 x @ ldi16 R1 y @ [ alu fn R0 R1; halt 5 ]) in
    run m ~steps:5;
    let f = (ctx m).flags in
    printf "%-22s r0 = 0x%04x  Z=%b C=%b\n" name (ctx m).regs.r0 f.z f.c
  in
  case "add 0xFFFF + 1" Add 0xFFFF 1;
  case "add 2 + 3" Add 2 3;
  case "sub 5 - 3 (no borrow)" Sub 5 3;
  case "sub 3 - 5 (borrow)" Sub 3 5;
  case "sub 7 - 7" Sub 7 7;
  case "shl 0x8001 << 1" Shl 0x8001 1;
  case "shr 0x0003 >> 1" Shr 0x0003 1;
  case "shl by 16 = by 0" Shl 0x1234 16;
  case "xor 0xFF00 ^ 0x0FF0" Xor 0xFF00 0x0FF0;
  [%expect
    {|
    add 0xFFFF + 1         r0 = 0x0000  Z=true C=true
    add 2 + 3              r0 = 0x0005  Z=false C=false
    sub 5 - 3 (no borrow)  r0 = 0x0002  Z=false C=true
    sub 3 - 5 (borrow)     r0 = 0xfffe  Z=false C=false
    sub 7 - 7              r0 = 0x0000  Z=true C=true
    shl 0x8001 << 1        r0 = 0x0002  Z=false C=true
    shr 0x0003 >> 1        r0 = 0x0001  Z=false C=true
    shl by 16 = by 0       r0 = 0x1234  Z=false C=false
    xor 0xFF00 ^ 0x0FF0    r0 = 0xf0f0  Z=false C=false
    |}]
;;

let%expect_test "nop: copy r0, r0 changes nothing" =
  printf "nop = 0x%04x\n" (Encode.to_word nop);
  (* Set Z and C first (0xFFFF + 1), then run nops: registers and flags stay. *)
  let m = machine (ldi16 R0 0xFFFF @ [ ldi R1 Low_byte 1; alu Add R0 R1; nop; nop; halt 6 ]) in
  run m ~steps:4;
  let before = ctx m in
  run m ~steps:2;
  printf "unchanged: %b\n" (M.Context.equal { before with pc = 0 } { (ctx m) with pc = 0 });
  show_regs m;
  show_flags m;
  [%expect
    {|
    nop = 0xce00
    unchanged: true
    ((r0 0) (r1 1) (r2 0) (r3 0))
    ((z true) (c true) (t false) (a false))
    |}]
;;

let%expect_test "rX = rY + rZ: copy, then add" =
  (* r0 = r1 + r2 with r1 = 30, r2 = 12; r1 and r2 are kept. *)
  let m =
    machine
      ~regs:{ r0 = 0; r1 = 30; r2 = 12; r3 = 0 }
      [ alu Copy R0 R1; alu Add R0 R2; halt 2 ]
  in
  run m ~steps:2;
  show_regs m;
  [%expect {| ((r0 42) (r1 30) (r2 12) (r3 0)) |}]
;;

let%expect_test "compare = sub, flags only: registers are kept" =
  let case x y =
    let m =
      machine
        ~regs:{ r0 = x; r1 = y; r2 = 0; r3 = 0 }
        [ compare_ R0 R1; jmp Z 4; jmp Not_c 5; halt 3; halt 4; halt 5 ]
    in
    run m ~steps:4;
    let t = ctx m in
    printf "compare %d, %d: r0 = %d, r1 = %d, ends at %s\n" x y t.regs.r0 t.regs.r1
      (match t.pc with 3 -> "greater" | 4 -> "equal" | _ -> "less")
  in
  case 7 7;
  case 9 2;
  case 2 9;
  [%expect
    {|
    compare 7, 7: r0 = 7, r1 = 7, ends at equal
    compare 9, 2: r0 = 9, r1 = 2, ends at greater
    compare 2, 9: r0 = 2, r1 = 9, ends at less
    |}]
;;

let%expect_test "repeat with r1--: the body runs r1 times" =
  (* 0: r1 = 3; 1: r0 = 1; 2: r2 += r0; 3: if --r1 <> 0 goto 2; 4: halt *)
  let m =
    machine
      [ ldi R1 Low_byte 3; ldi R0 Low_byte 1; alu Add R2 R0; jmp R1_dec_nz 2; halt 4 ]
  in
  run m ~steps:20;
  show_regs m;
  [%expect {| ((r0 1) (r1 0) (r2 3) (r3 0)) |}]
;;

let%expect_test "call and return (1 level, link register)" =
  (* 0: call 3; 1: r1 = 7; 2: halt; 3: r0 = 9; 4: return *)
  let m =
    machine [ jmp Call 3; ldi R1 Low_byte 7; halt 2; ldi R0 Low_byte 9; jmp Return 0 ]
  in
  run m ~steps:6 ~show:true;
  show_regs m;
  [%expect
    {|
    ((pc 0) Retired (effects ()))
    ((pc 3) Retired (effects ()))
    ((pc 4) Retired (effects ()))
    ((pc 1) Retired (effects ()))
    ((pc 2) Retired (effects ()))
    ((pc 2) Retired (effects ()))
    ((r0 9) (r1 7) (r2 0) (r3 0))
    |}]
;;

let%expect_test "data memory: the register is the address, the word is in SRAM" =
  (* r0 = address 5, r1 = 0x1234. [r0] = r1; r2 = [r0]. Then address 200, past the
     64-word data memory: the write is dropped and the read gives 0. *)
  let m =
    machine
      ~regs:{ r0 = 5; r1 = 0x1234; r2 = 0; r3 = 200 }
      [ mov From_reg R1 (Port_mem R0)
      ; mov To_reg R2 (Port_mem R0)
      ; mov From_reg R1 (Port_mem R3)
      ; mov To_reg R0 (Port_mem R3)
      ; halt 4
      ]
  in
  run m ~steps:4 ~show:true;
  show_regs m;
  printf "data_mem[5] = 0x%04x\n" m.data_mem.(5);
  [%expect
    {|
    ((pc 0) Retired (effects ((Mem_write (addr 5) (data 4660)))))
    ((pc 1) Retired (effects ((Mem_read (addr 5) (data 4660)))))
    ((pc 2) Retired (effects ((Mem_write (addr 200) (data 4660)))))
    ((pc 3) Retired (effects ((Mem_read (addr 200) (data 0)))))
    ((r0 0) (r1 4660) (r2 4660) (r3 200))
    data_mem[5] = 0x1234
    |}]
;;

let%expect_test "no data memory (data_mem_words = 0)" =
  let m =
    machine
      ~config:{ M.Config.default with data_mem_words = 0 }
      ~regs:{ r0 = 0; r1 = 0xAAAA; r2 = 0x5555; r3 = 0 }
      [ mov From_reg R1 (Port_mem R0); mov To_reg R2 (Port_mem R0); halt 2 ]
  in
  run m ~steps:2;
  show_regs m;
  [%expect {| ((r0 0) (r1 43690) (r2 0) (r3 0)) |}]
;;

let%expect_test "threads share data memory" =
  (* Thread 1 writes [r0] = r1; thread 0 then reads it. Slots: thread 1 runs in slot 0,
     thread 0 in slot 8. Both start at their own address. *)
  let prog =
    [ mov To_reg R2 (Port_mem R0); halt 1 (* thread 0 *)
    ; mov From_reg R1 (Port_mem R0); halt 3 (* thread 1 *) ]
  in
  let m =
    M.Machine.create
      ~imem:(Array.of_list (List.map prog ~f:Encode.to_word))
      ~slot_table:(Array.init 16 ~f:(function 0 -> Some 1 | 8 -> Some 0 | _ -> None))
      ~threads:
        (Array.init 8 ~f:(function
          | 1 -> M.Context.create ~regs:{ M.Regs.zero with r0 = 7; r1 = 42 } ~start:2 ()
          | _ -> M.Context.create ~regs:{ M.Regs.zero with r0 = 7 } ~start:0 ()))
      ()
  in
  for _ = 1 to 16 do
    Option.iter (M.Machine.cycle m) ~f:(fun e ->
      print_s [%message "" ~slot:(e.slot : int) ~thread:(e.thread : int) ~pc:(e.pc : int)])
  done;
  printf "thread 0 r2 = %d\n" m.threads.(0).regs.r2;
  [%expect
    {|
    ((slot 0) (thread 1) (pc 2))
    ((slot 8) (thread 0) (pc 0))
    thread 0 r2 = 42
    |}]
;;

let%expect_test "I/O: SET with delay and side-set; WAIT stalls, then times out" =
  (* sideset_bits = 2: field 0b10_011 is side-set 0b10 and delay 3. *)
  let m =
    machine
      ~config:{ M.Config.default with sideset_bits = 2 }
      [ Io { bank = Bank1; delay_sideset = 0b10011; op = Set { dst = Set_pins; value = 1 } }
      ; Io { bank = Bank0; delay_sideset = 0; op = Wait { kind = Pin_high; selector = 2 } }
      ; jmp T 5
      ; halt 3
      ; halt 4
      ; halt 5
      ]
  in
  let steps = ref 0 in
  let io ~thread:_ = { M.Io_view.none with wait_timed_out = !steps >= 6 } in
  for _ = 1 to 8 do
    incr steps;
    run m ~steps:1 ~show:true ~io
  done;
  show_flags m;
  [%expect
    {|
    ((pc 0) Retired
     (effects ((Side_set (value 2) (count 2)) (Set (dst Set_pins) (value 1)))))
    ((pc 1) Delayed (effects ()))
    ((pc 1) Delayed (effects ()))
    ((pc 1) Delayed (effects ()))
    ((pc 1) Stalled (effects ()))
    ((pc 1) Retired (effects ((Side_set (value 0) (count 2)))))
    ((pc 2) Retired (effects ()))
    ((pc 5) Retired (effects ()))
    ((z false) (c false) (t true) (a false))
    |}]
;;

let%expect_test "an illegal word does not retire" =
  let m = M.Machine.create ~imem:[| 0xC01F |] ~slot_table ~threads:(Array.init 8 ~f:(fun _ -> M.Context.create ~start:0 ())) () in
  run m ~steps:2 ~show:true;
  [%expect
    {|
    ((pc 0) Illegal (effects ()))
    ((pc 0) Illegal (effects ()))
    |}]
;;

let%expect_test "slot table rules" =
  let table l = Array.init 16 ~f:(fun i -> List.Assoc.find l ~equal:Int.equal i) in
  let check name l =
    printf "%s: %s\n" name
      (match M.Slot_table.validate (table l) with
       | Ok () -> "ok"
       | Error e -> Error.to_string_hum e)
  in
  check "4 slots, 4 apart" [ 0, 0; 4, 0; 8, 0; 12, 0 ];
  check "8 threads, 2 slots each" (List.init 16 ~f:(fun i -> i, i % 8));
  check "3 apart" [ 0, 0; 3, 0 ];
  check "3 apart around the end" [ 1, 0; 14, 0 ];
  check "5 slots" [ 0, 1; 3, 1; 6, 1; 9, 1; 12, 1 ];
  check "thread 9" [ 0, 9 ];
  [%expect
    {|
    4 slots, 4 apart: ok
    8 threads, 2 slots each: ok
    3 apart: thread 0: slots (0 3) are less than 4 apart
    3 apart around the end: thread 0: slots (1 14) are less than 4 apart
    5 slots: thread 1 has 5 slots, at most 4
    thread 9: slot table names thread 9
    |}]
;;
