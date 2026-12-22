(* Host link protocol: the single definition of the transfer format.
   Plan: board 8 and 16, roadmap step 2.

   The RTL (burst.ml) takes its constants from here, and the software side below
   (used by the tests and, later, the generated host library) builds and parses
   transfers with the same definitions.

   {2 Physical layer}

   SPI target, mode 0 (SCK idles low, both sides sample on the rising edge), MSB first,
   16-bit words. ui_in[0] = SCK, ui_in[1] = CS_n, ui_in[2] = MOSI, uo_out[0] = MISO.
   The chip samples the pins with its own clock (no second clock domain), so:
   - SCK high and low each last at least 3 chip clocks: SCK <= clk / 6 (10 MHz at 60 MHz).
   - MISO changes 4 chip clocks after each SCK rising edge (after the host has sampled),
     so the host sees each bit well before its next rising edge.
   - Wait at least 4 chip clocks after CS_n falls before the first SCK edge.
   - CS_n high ends the transfer at once; a partial word is dropped.

   {2 Transfer}

   Word 0, header: thread [15:13] | destination [12:11] | read [10] | length [9:0]
   Word 1, address: start address (auto-increments per data word).
   Then, for a write: [length] data words. For a read: the host clocks words (MOSI is
   ignored) while MISO carries the reply, starting with the count word in word 2:
   - count word: [9:0] = data words that follow (at most [length]; fewer is a short
     read), [15:10] = 0.
   - then the data words.
   MISO is 0 during words 0 and 1, and after the reply.

   {2 Destinations}

   - FIFO (0): thread [thread]'s TX FIFO (write) or RX FIFO (read). Every group of up
     to 8 data words travels with 1 tag word holding their 2-bit FIFO tags (word k of the
     group at bits [2k+1:2k]). Writes: the tag word comes before its group. Reads: after
     its group (the chip learns a tag only when it pops the word). [length] counts data
     words only. A read returns at most the words the RX FIFO holds. A write to a full TX
     FIFO drops the word and sets the overflow status flag.
   - Configuration (1): writes Config.Registers at (thread, address). Write only: a read
     returns count 0. (No read-back path, to save area.)
   - SRAM (2): address < 0x8000 is the instruction SRAM (thread ignored); addresses past
     its end are dropped on write and end a read. 0x8000 and up: data SRAM (roadmap step
     9; nothing there yet).
   - Status (3): read-only words, thread ignored. 0: chip id. 1: host link flags (write
     1s to clear). Later steps add FIFO levels and thread errors. *)

open! Core

let word_bits = 16

(* Destination codes *)
let dest_fifo = 0
let dest_config = 1
let dest_sram = 2
let dest_status = 3

(* Header fields: (hi, lo) *)
let thread_field = 15, 13
let dest_field = 12, 11
let read_field = 10, 10
let length_field = 9, 0
let max_length = (1 lsl 10) - 1
let fifo_group = 8

(* Status words *)
let chip_id = 0xE701
let status_chip_id = 0
let status_flags = 1
let status_words = 2
let flag_tx_overflow = 0 (** bit: a FIFO write found the TX FIFO full *)

let flag_aborted = 1 (** bit: CS_n rose before the transfer's last word *)

(* Instruction SRAM region of the SRAM destination. *)
let imem_limit = Params.imem_words
let data_sram_base = 0x8000

type dest =
  | Fifo
  | Config
  | Sram
  | Status
[@@deriving sexp, equal]

let dest_code = function
  | Fifo -> dest_fifo
  | Config -> dest_config
  | Sram -> dest_sram
  | Status -> dest_status
;;

let put (hi, lo) v =
  if v < 0 || v >= 1 lsl (hi - lo + 1) then raise_s [%message "header field" (v : int)];
  v lsl lo
;;

let header ~thread ~dest ~read ~length =
  put thread_field thread
  lor put dest_field (dest_code dest)
  lor put read_field (Bool.to_int read)
  lor put length_field length
;;

(* {2 Software side: the MOSI words of a transfer and the parsing of its reply} *)

type tagged =
  { data : int
  ; tag : int (** 0 data, 1 end of message, 2 header, 3 status *)
  }
[@@deriving sexp, equal]

let tag_word tags = List.foldi tags ~init:0 ~f:(fun k w t -> w lor (t lsl (2 * k)))

let write ~thread ~dest ~address data =
  header ~thread ~dest ~read:false ~length:(List.length data) :: address :: data
;;

let write_fifo ~thread (words : tagged list) =
  let body =
    List.chunks_of words ~length:fifo_group
    |> List.concat_map ~f:(fun group ->
      tag_word (List.map group ~f:(fun w -> w.tag)) :: List.map group ~f:(fun w -> w.data))
  in
  header ~thread ~dest:Fifo ~read:false ~length:(List.length words) :: 0 :: body
;;

(* Words the host must clock for a read of [length]: header, address, count, the data
   and (FIFO) the tag words. *)
let read ~thread ~dest ~address ~length =
  let tag_words =
    match dest with
    | Fifo -> (length + fifo_group - 1) / fifo_group
    | Config | Sram | Status -> 0
  in
  header ~thread ~dest ~read:true ~length :: address :: List.init (1 + length + tag_words) ~f:(fun _ -> 0)
;;

(* [miso] = the words received during the transfer, word 0 first. *)
let parse_read ~dest miso =
  match List.drop miso 2 with
  | [] -> raise_s [%message "reply too short"]
  | count_word :: rest ->
    let count = count_word land max_length in
    (match dest with
     | Config | Sram | Status -> List.take rest count |> List.map ~f:(fun data -> { data; tag = 0 })
     | Fifo ->
       let rec groups left words =
         if left = 0
         then []
         else (
           let n = Int.min left fifo_group in
           let data = List.take words n in
           let tagw = List.nth_exn words n in
           List.mapi data ~f:(fun k d -> { data = d; tag = (tagw lsr (2 * k)) land 3 })
           @ groups (left - n) (List.drop words (n + 1)))
       in
       groups count rest)
;;
