(* SPI target: pins <-> 16-bit words.
   Plan: board 8, roadmap step 2.

   Mode 0, MSB first (header.ml has the timing rules). SCK, CS_n and MOSI are sampled
   with the chip clock through 2-flop synchronizers, so there is no second clock domain
   and no asynchronous FIFO. On the 16th SCK rising edge of a word, [word_done] is high
   for 1 cycle with the received [word], and the MISO shifter loads [reply]: the word to
   send next. [reply] may depend combinationally on [word]. *)

open! Core
open Hardcaml
open Signal

module I = struct
  type 'a t =
    { clock : 'a
    ; clear : 'a
    ; sck : 'a
    ; cs_n : 'a
    ; mosi : 'a
    ; reply : 'a [@bits Header.word_bits]
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { active : 'a (** CS_n low (synchronized). *)
    ; word_done : 'a
    ; word : 'a [@bits Header.word_bits]
    ; miso : 'a
    }
  [@@deriving hardcaml]
end

let create (_scope : Scope.t) (i : _ I.t) : _ O.t =
  let spec = Reg_spec.create ~clock:i.clock ~clear:i.clear () in
  let sync s = pipeline spec ~n:2 s in
  let sck = sync i.sck
  and active = ~:(sync i.cs_n)
  and mosi = sync i.mosi in
  let rise = active &: sck &: ~:(reg spec sck) in
  let w = Header.word_bits in
  let bit = Always.Variable.reg spec ~width:(Int.ceil_log2 w) in
  let shift_in = Always.Variable.reg spec ~width:(w - 1) in
  let shift_out = Always.Variable.reg spec ~width:w in
  let last = bit.value ==:. w - 1 in
  let word = shift_in.value @: mosi in
  Always.(
    compile
      [ if_
          ~:active
          [ bit <--. 0; shift_in <--. 0; shift_out <--. 0 ]
          [ when_
              rise
              [ bit <-- bit.value +:. 1
              ; shift_in <-- lsbs word
              ; if_ last [ shift_out <-- i.reply ] [ shift_out <-- sll shift_out.value 1 ]
              ]
          ]
      ]);
  { active; word_done = rise &: last; word; miso = reg spec (msb shift_out.value) }
;;
