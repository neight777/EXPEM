(* Software SPI host for simulation (not hardware).
   Plan: roadmap step 2.

   Bit-bangs a transfer through callbacks, following the timing rules in header.ml, so
   the same driver works on the host link alone and on the whole chip. *)

open! Core

type pins =
  { set : sck:bool -> cs_n:bool -> mosi:bool -> unit
  ; miso : unit -> bool
  ; cycle : unit -> unit (** 1 chip clock *)
  }

(* Sends [words] in 1 transfer (CS_n low throughout) and returns the words received on
   MISO. [half_period] is in chip clocks: 3 is the fastest allowed (SCK = clk / 6). *)
let transfer ?(half_period = 3) (p : pins) words =
  let wait n = for _ = 1 to n do p.cycle () done in
  p.set ~sck:false ~cs_n:true ~mosi:false;
  wait 4;
  p.set ~sck:false ~cs_n:false ~mosi:false;
  wait 4;
  let received =
    List.map words ~f:(fun word ->
      List.fold (List.range ~stride:(-1) 15 (-1)) ~init:0 ~f:(fun acc bit ->
        let mosi = (word lsr bit) land 1 = 1 in
        p.set ~sck:false ~cs_n:false ~mosi;
        wait half_period;
        (* Mode 0: sample on the rising edge. *)
        let b = Bool.to_int (p.miso ()) in
        p.set ~sck:true ~cs_n:false ~mosi;
        wait half_period;
        (acc lsl 1) lor b))
  in
  p.set ~sck:false ~cs_n:false ~mosi:false;
  wait half_period;
  p.set ~sck:false ~cs_n:true ~mosi:false;
  wait 8;
  received
;;

(* Sends only part of a transfer, then raises CS_n: [bits] bits of [words]. *)
let partial ?(half_period = 3) (p : pins) words ~bits =
  let wait n = for _ = 1 to n do p.cycle () done in
  p.set ~sck:false ~cs_n:false ~mosi:false;
  wait 4;
  let all = List.concat_map words ~f:(fun w -> List.init 16 ~f:(fun k -> (w lsr (15 - k)) land 1 = 1)) in
  List.iter (List.take all bits) ~f:(fun mosi ->
    p.set ~sck:false ~cs_n:false ~mosi;
    wait half_period;
    p.set ~sck:true ~cs_n:false ~mosi;
    wait half_period);
  p.set ~sck:false ~cs_n:true ~mosi:false;
  wait 8
;;
