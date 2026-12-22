(* Configuration register tests.
   Plan: roadmap step 3.

   The map listing below is the register map as the host and the assembler see it;
   the RTL tests write a config image through the host-link write port and check that
   every field reads back as the image says. *)

open! Core
open Hardcaml
open EXPEM.Config
module Map = Regmap
module T = Regmap.Thread_regs
module C = Regmap.Chip_regs

let%expect_test "register map" =
  List.iter Map.all ~f:(fun r ->
    printf
      "%04x %-6s %-13s x%-2d %-6s %4d  %s\n"
      r.base
      (match r.scope with Chip -> "chip" | Thread -> "thread")
      r.name
      r.count
      (match r.storage with Stored -> "" | Window -> "window")
      (Map.stored_bits_of r)
      (List.map r.fields ~f:(fun f -> sprintf "%s:%d" f.name f.width) |> String.concat ~sep:" "));
  printf "stored bits (flip-flops): %d\n" Map.stored_bits;
  [%expect
    {|
    0000 thread thread_ctrl   x1           88  enable:1 start:8 sideset_bits:2
    0001 thread init_regs     x4  window    0  value:16
    0005 thread pins_out      x1           80  base:5 count:5
    0006 thread pins_in       x1           80  base:5 count:5
    0007 thread pins_set      x1           64  base:5 count:3
    0008 thread pins_misc     x1           80  sideset_base:5 jmp_pin:5
    0009 thread fifo_ctrl     x1           48  tx_from_thread:1 tx_src_thread:3 autopull:1 autopush:1
    000a thread frame0        x1          120  enable:1 start_bits:2 start_level:1 data_bits_m1:5 msb_first:1 parity:3 stop_bits:2
    000b thread frame1        x1           88  ack:2 invert:1 idle_level:1 lanes:2 ddr:1 clock_mode:2 cpol:1 cpha:1
    8000 chip   slot          x16          64  valid:1 thread:3
    8010 chip   pin_in        x8           40  invert_in:1 filter:2 edges:2
    8018 chip   pin_out       x8           64  drive:2 invert_out:1 idle_level:1 owner:3 ddr:1
    8020 chip   pin_bidir     x8          104  invert_in:1 filter:2 edges:2 drive:2 invert_out:1 idle_level:1 owner:3 ddr:1
    8028 chip   pin_common    x1            4  debounce_ticks:4
    8029 chip   data_mem_base x1            9  base:9
    802a chip   data_mem_size x1           10  words:10
    802b chip   fifo_map      x16         208  base:9 size_log2:4
    803b chip   hostlink      x1           10  lanes_in:2 lanes_out:2 attention_enable:1 attention_pin:5
    stored bits (flip-flops): 1161
    |}]
;;

let%expect_test "config image -> host-link writes" =
  let img = Map.Image.create () in
  Map.Image.set img ~thread:6 T.enable 1;
  Map.Image.set img ~thread:6 T.start 0x40;
  Map.Image.set img ~thread:6 ~index:1 T.init_value 0x48;
  Map.Image.set img ~index:3 C.slot_valid 1;
  Map.Image.set img ~index:3 C.slot_thread 6;
  List.iter (Map.Image.writes img) ~f:(fun w ->
    printf "thread %d  address 0x%04x  data 0x%04x\n" w.thread w.address w.data);
  [%expect
    {|
    thread 0  address 0x8003  data 0x000d
    thread 6  address 0x0000  data 0x0081
    thread 6  address 0x0002  data 0x0048
    |}]
;;

let%expect_test "image refuses values that do not fit and wrong scopes" =
  let img = Map.Image.create () in
  let try_ f =
    match Or_error.try_with f with
    | Ok () -> print_endline "ok"
    | Error e -> print_s [%sexp (e : Error.t)]
  in
  try_ (fun () -> Map.Image.set img ~thread:0 T.sideset_bits 4);
  try_ (fun () -> Map.Image.set img T.enable 1);
  try_ (fun () -> Map.Image.set img ~thread:0 C.debounce_ticks 1);
  try_ (fun () -> Map.Image.set img ~index:16 C.slot_valid 1);
  [%expect
    {|
    ("value does not fit" thread_ctrl sideset_bits (v 4) (f.width 2))
    ("thread register needs a thread 0-7" thread_ctrl)
    ("chip register takes no thread" pin_common)
    ("index out of range" (f.reg_name slot) (index 16))
    |}]
;;

(* A test circuit: the write port in, every stored word and 1 window strobe out. *)
let circuit () =
  let spec = Reg_spec.create ~clock:(Signal.input "clock" 1) ~clear:(Signal.input "clear" 1) () in
  let write = Registers.Write.Of_signal.inputs () in
  (* Cyclesim has 1 clock: build the enable-register model, not the clock-gated one. *)
  let t = EXPEM.Tt.Target.with_ Simulation (fun () -> Registers.create spec write) in
  let words =
    Hashtbl.to_alist t.words
    |> List.map ~f:(fun ((r, th, i), q) -> Signal.output (sprintf "o_%s_%d_%d" r th i) q)
  in
  let strobe =
    Signal.output "o_window" (Registers.window_write t ~thread:2 ~index:1 T.init_regs)
  in
  Circuit.create_exn ~name:"config_test" (strobe :: words)
;;

let field_value sim (f : Map.field) ~thread ~index =
  let r = Map.reg_of f in
  let th = match r.scope with Chip -> 0 | Thread -> thread in
  let w = Bits.to_int !(Cyclesim.out_port sim (sprintf "o_%s_%d_%d" r.name th index)) in
  (w lsr f.lo) land ((1 lsl f.width) - 1)
;;

(* Every stored field of every copy, as (field, thread, index). *)
let all_fields =
  List.concat_map Map.all ~f:(fun r ->
    match r.storage with
    | Window -> []
    | Stored ->
      let threads = match r.scope with Chip -> [ 0 ] | Thread -> List.init 8 ~f:Fn.id in
      List.concat_map threads ~f:(fun th ->
        List.concat_map (List.init r.count ~f:Fn.id) ~f:(fun i ->
          List.map r.fields ~f:(fun f -> f, th, i))))
;;

let image_value img (f : Map.field) ~thread ~index =
  match (Map.reg_of f).scope with
  | Chip -> Map.Image.get img ~index f
  | Thread -> Map.Image.get img ~thread ~index f
;;

let%expect_test "RTL: reset values, then a random image written through the host link" =
  let sim = Cyclesim.create (circuit ()) in
  let port = Cyclesim.in_port sim in
  let set name v = (port name) := Bits.of_int ~width:(Bits.width !(port name)) v in
  set "clear" 1;
  Cyclesim.cycle sim;
  set "clear" 0;
  let mismatches img =
    List.count all_fields ~f:(fun (f, thread, index) ->
      field_value sim f ~thread ~index <> image_value img f ~thread ~index)
  in
  printf "after reset, fields differing from reset values: %d\n" (mismatches (Map.Image.create ()));
  (* Random value in every stored field. *)
  let st = Random.State.make [| 3 |] in
  let img = Map.Image.create () in
  List.iter all_fields ~f:(fun (f, thread, index) ->
    let v = Random.State.int st (1 lsl f.width) in
    match (Map.reg_of f).scope with
    | Chip -> Map.Image.set img ~index f v
    | Thread -> Map.Image.set img ~thread ~index f v);
  let write ~thread ~address ~data =
    set "enable" 1;
    set "thread" thread;
    set "address" address;
    set "data" data;
    Cyclesim.cycle sim;
    set "enable" 0;
    Cyclesim.cycle sim
  in
  let writes = Map.Image.writes img in
  List.iter writes ~f:(fun w -> write ~thread:w.thread ~address:w.address ~data:w.data);
  printf "%d writes; fields differing from the image: %d\n" (List.length writes) (mismatches img);
  (* An unmapped address and a chip write with a different thread number. *)
  write ~thread:0 ~address:0x7FFF ~data:0xFFFF;
  write ~thread:5 ~address:0x8003 ~data:0x0009;
  Map.Image.set img ~index:3 C.slot_valid 1;
  Map.Image.set img ~index:3 C.slot_thread 4;
  printf "after unmapped write and chip write from thread 5: %d differ\n" (mismatches img);
  [%expect
    {|
    after reset, fields differing from reset values: 0
    124 writes; fields differing from the image: 0
    after unmapped write and chip write from thread 5: 0 differ
    |}]
;;

let%expect_test "RTL: a thread-block write changes only that thread's copy" =
  let sim = Cyclesim.create (circuit ()) in
  let port = Cyclesim.in_port sim in
  let set name v = (port name) := Bits.of_int ~width:(Bits.width !(port name)) v in
  set "clear" 1;
  Cyclesim.cycle sim;
  set "clear" 0;
  set "enable" 1;
  set "thread" 3;
  set "address" (Map.address T.start ~index:0);
  set "data" 0x0FFF;
  Cyclesim.cycle sim;
  set "enable" 0;
  for th = 0 to 7 do
    printf "thread %d start = %d\n" th (field_value sim T.start ~thread:th ~index:0)
  done;
  [%expect
    {|
    thread 0 start = 0
    thread 1 start = 0
    thread 2 start = 0
    thread 3 start = 255
    thread 4 start = 0
    thread 5 start = 0
    thread 6 start = 0
    thread 7 start = 0
    |}]
;;

let%expect_test "RTL: a window register is a 1-cycle write strobe" =
  let sim = Cyclesim.create (circuit ()) in
  let port = Cyclesim.in_port sim in
  let set name v = (port name) := Bits.of_int ~width:(Bits.width !(port name)) v in
  let strobe () = Bits.to_int !(Cyclesim.out_port sim "o_window") in
  let try_ ~thread ~index =
    set "enable" 1;
    set "thread" thread;
    set "address" (Map.address T.init_value ~index);
    Cyclesim.cycle sim;
    printf "write thread %d r%d -> strobe for thread 2 r1: %d\n" thread index (strobe ())
  in
  try_ ~thread:2 ~index:1;
  try_ ~thread:2 ~index:0;
  try_ ~thread:3 ~index:1;
  [%expect
    {|
    write thread 2 r1 -> strobe for thread 2 r1: 1
    write thread 2 r0 -> strobe for thread 2 r1: 0
    write thread 3 r1 -> strobe for thread 2 r1: 0
    |}]
;;

let%expect_test "silicon build: 1 clock gate per stored word, no enable muxes" =
  let spec = Reg_spec.create ~clock:(Signal.input "clock" 1) ~clear:(Signal.input "clear" 1) () in
  let write = Registers.Write.Of_signal.inputs () in
  let t = EXPEM.Tt.Target.with_ Synthesis (fun () -> Registers.create spec write) in
  let outputs =
    Hashtbl.to_alist t.words
    |> List.map ~f:(fun ((r, th, i), q) -> Signal.output (sprintf "o_%s_%d_%d" r th i) q)
  in
  let gates, regs =
    Signal_graph.fold (Signal_graph.create outputs) ~init:(0, 0) ~f:(fun (g, r) s ->
      match s with
      | Inst _ -> g + 1, r
      | Reg { register; _ } ->
        let unused e = Signal.is_empty e || (Signal.Type.is_const e && Bits.to_int (Signal.Type.const_value e) = 1) in
        if not (unused register.reg_enable && Signal.is_empty register.reg_clear)
        then raise_s [%message "enable or clear logic on a gated register"];
        g, r + Signal.width s
      | _ -> g, r)
  in
  print_s [%message (Hashtbl.length t.words : int) (gates : int) (regs : int)];
  [%expect {| (("Hashtbl.length t.words" 124) (gates 124) (regs 1161)) |}]
;;
