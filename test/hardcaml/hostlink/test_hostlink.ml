(* Host link tests.
   Plan: roadmap step 2.

   The host link alone in Cyclesim, with software models around it: the instruction
   SRAM (1-cycle read latency, like the IHP macro), a TX and an RX FIFO, and a log of
   configuration writes. A software SPI host (Hostlink.Spi_host) drives the pins at the
   fastest allowed rate, SCK = clk / 6. *)

open! Core
open Hardcaml
open EXPEM.Hostlink
module H = Header
module Sim = Cyclesim.With_interface (Top.I) (Top.O)

type t =
  { sim : Sim.t
  ; imem : int array
  ; rx : (int * int) Queue.t (** (data, tag) *)
  ; tx : (int * int) Queue.t
  ; mutable tx_capacity : int
  ; cfg : (int * int * int) Queue.t (** (thread, address, data) *)
  }

let create () =
  let sim =
    Sim.create (Top.create (Scope.create ~flatten_design:true ()))
  in
  let t =
    { sim
    ; imem = Array.create ~len:256 0
    ; rx = Queue.create ()
    ; tx = Queue.create ()
    ; tx_capacity = 1000
    ; cfg = Queue.create ()
    }
  in
  let i = Cyclesim.inputs sim in
  i.clear := Bits.vdd;
  Cyclesim.cycle sim;
  i.clear := Bits.gnd;
  t
;;

let set (r : Bits.t ref) v = r := Bits.of_int ~width:(Bits.width !r) v
let get (r : Bits.t ref) = Bits.to_int !r

(* 1 chip clock, with the models reacting to what the design drives in it. *)
let cycle t =
  let i = Cyclesim.inputs t.sim
  and o = (Cyclesim.outputs t.sim).burst in
  (match Queue.peek t.rx with
   | Some (d, tag) ->
     set i.rx_data d;
     set i.rx_tag tag
   | None ->
     set i.rx_data 0;
     set i.rx_tag 0);
  set i.rx_available (Queue.length t.rx);
  set i.tx_full (Bool.to_int (Queue.length t.tx >= t.tx_capacity));
  (* What the design presents during this cycle (its outputs are registered). *)
  let men = get o.imem_men
  and wen = get o.imem_wen
  and ren = get o.imem_ren
  and addr = get o.imem_addr
  and din = get o.imem_din
  and cfg_en = get o.cfg_enable
  and cfg = get o.cfg_thread, get o.cfg_address, get o.cfg_data
  and push = get o.tx_push
  and txw = get o.tx_data, get o.tx_tag
  and pop = get o.rx_pop in
  Cyclesim.cycle t.sim;
  if men = 1 && wen = 1 then t.imem.(addr) <- din;
  if men = 1 && ren = 1 then set i.imem_rdata t.imem.(addr);
  if cfg_en = 1 then Queue.enqueue t.cfg cfg;
  if push = 1 then Queue.enqueue t.tx txw;
  if pop = 1 then ignore (Queue.dequeue_exn t.rx : int * int)
;;

let pins t : Spi_host.pins =
  let i = Cyclesim.inputs t.sim in
  { set =
      (fun ~sck ~cs_n ~mosi ->
        set i.sck (Bool.to_int sck);
        set i.cs_n (Bool.to_int cs_n);
        set i.mosi (Bool.to_int mosi))
  ; miso = (fun () -> get (Cyclesim.outputs t.sim).miso = 1)
  ; cycle = (fun () -> cycle t)
  }
;;

let transfer t words = Spi_host.transfer (pins t) words

let read t ~dest ?(thread = 0) ~address ~length () =
  transfer t (H.read ~thread ~dest ~address ~length) |> H.parse_read ~dest
;;

let show_data words = print_s [%sexp (List.map words ~f:(fun (w : H.tagged) -> sprintf "%04x" w.data) : string list)]
let flags t = (List.hd_exn (read t ~dest:Status ~address:1 ~length:1 ())).data

let%expect_test "status: chip id and flags" =
  let t = create () in
  show_data (read t ~dest:Status ~address:0 ~length:2 ());
  (* Short read: only 2 status words exist. *)
  show_data (read t ~dest:Status ~address:1 ~length:5 ());
  [%expect
    {|
    (e701 0000)
    (0000)
    |}]
;;

let%expect_test "instruction SRAM: burst write, read back, short read at the end" =
  let t = create () in
  let program = List.init 10 ~f:(fun k -> 0x1000 + (k * 0x111)) in
  ignore (transfer t (H.write ~thread:0 ~dest:Sram ~address:0x20 program) : int list);
  printf "imem[0x20..0x29] = %s\n"
    (List.init 10 ~f:(fun k -> sprintf "%04x" t.imem.(0x20 + k)) |> String.concat ~sep:" ");
  show_data (read t ~dest:Sram ~address:0x20 ~length:10 ());
  t.imem.(254) <- 0xAAAA;
  t.imem.(255) <- 0x5555;
  show_data (read t ~dest:Sram ~address:254 ~length:8 ());
  (* Past the instruction SRAM, and the data SRAM (not built yet): nothing. *)
  show_data (read t ~dest:Sram ~address:0x8000 ~length:4 ());
  [%expect
    {|
    imem[0x20..0x29] = 1000 1111 1222 1333 1444 1555 1666 1777 1888 1999
    (1000 1111 1222 1333 1444 1555 1666 1777 1888 1999)
    (aaaa 5555)
    ()
    |}]
;;

let%expect_test "configuration writes: thread, address, data; reads return nothing" =
  let t = create () in
  ignore (transfer t (H.write ~thread:5 ~dest:Config ~address:0x0005 [ 0x0123; 0x0456 ]) : int list);
  ignore (transfer t (H.write ~thread:0 ~dest:Config ~address:0x8003 [ 0x000D ]) : int list);
  Queue.iter t.cfg ~f:(fun (th, a, d) -> printf "thread %d  address %04x  data %04x\n" th a d);
  show_data (read t ~dest:Config ~thread:5 ~address:0x0005 ~length:2 ());
  [%expect
    {|
    thread 5  address 0005  data 0123
    thread 5  address 0006  data 0456
    thread 0  address 8003  data 000d
    ()
    |}]
;;

let%expect_test "FIFO write: tags travel with the data, groups of 8" =
  let t = create () in
  let words =
    List.init 11 ~f:(fun k -> { H.data = 0x100 + k; tag = (if k = 0 then 2 else if k = 10 then 1 else 0) })
  in
  ignore (transfer t (H.write_fifo ~thread:3 words) : int list);
  print_s [%sexp (Queue.to_list t.tx |> List.map ~f:(fun (d, tag) -> sprintf "%03x/%d" d tag) : string list)];
  [%expect
    {| (100/2 101/0 102/0 103/0 104/0 105/0 106/0 107/0 108/0 109/0 10a/1) |}]
;;

let%expect_test "FIFO read: tags come back, short read when the FIFO holds fewer" =
  let t = create () in
  List.iteri [ 0x10; 0x11; 0x12; 0x13; 0x14; 0x15; 0x16; 0x17; 0x18; 0x19 ] ~f:(fun k d ->
    Queue.enqueue t.rx (d, if k = 9 then 1 else 0));
  let got = read t ~dest:Fifo ~thread:2 ~address:0 ~length:16 () in
  print_s [%sexp (List.map got ~f:(fun w -> sprintf "%02x/%d" w.data w.tag) : string list)];
  printf "left in RX FIFO: %d\n" (Queue.length t.rx);
  [%expect
    {|
    (10/0 11/0 12/0 13/0 14/0 15/0 16/0 17/0 18/0 19/1)
    left in RX FIFO: 0
    |}]
;;

let%expect_test "flags: TX overflow, aborted write, write 1 to clear" =
  let t = create () in
  t.tx_capacity <- 2;
  ignore (transfer t (H.write_fifo ~thread:0 (List.init 3 ~f:(fun k -> { H.data = k; tag = 0 }))) : int list);
  printf "after 3 words into a 2-word FIFO: flags %d, pushed %d\n" (flags t) (Queue.length t.tx);
  ignore (transfer t (H.write ~thread:0 ~dest:Status ~address:1 [ 1 ]) : int list);
  printf "after clearing: flags %d\n" (flags t);
  Spi_host.partial (pins t) (H.write ~thread:0 ~dest:Sram ~address:0 [ 1; 2 ]) ~bits:40;
  printf "after a write cut short: flags %d\n" (flags t);
  [%expect
    {|
    after 3 words into a 2-word FIFO: flags 1, pushed 2
    after clearing: flags 0
    after a write cut short: flags 2
    |}]
;;
