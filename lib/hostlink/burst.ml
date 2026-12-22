(* Transfer controller: header, address, bursts, reads with a count word.
   Plan: board 8 and 16, roadmap step 2.

   Takes words from spi_target.ml and turns them into writes (configuration, instruction
   SRAM, TX FIFO, status flags) or into the reply words of a read (instruction SRAM,
   status, RX FIFO). The transfer format is defined in header.ml.

   Read timing: on the word boundary that completes the address, the count word is
   computed combinationally and loaded straight into the MISO shifter. The first data
   word is fetched just after that boundary into [next_out], and every following
   boundary loads [next_out] and starts the next fetch. A word lasts at least 96 chip
   clocks (16 SCK periods of at least 6 clocks), so a fetch (2 clocks for the SRAM) is
   always ready in time. *)

open! Core
open Hardcaml
open Signal
module H = Header

let imem_addr_bits = Int.ceil_log2 Params.imem_words
let thread_bits = Int.ceil_log2 Params.threads

module I = struct
  type 'a t =
    { clock : 'a
    ; clear : 'a
    ; active : 'a
    ; word_done : 'a
    ; word : 'a [@bits H.word_bits]
    ; rx_available : 'a [@bits 10] (** RX FIFO of [fifo_thread]: words held. *)
    ; rx_data : 'a [@bits 16] (** RX FIFO of [fifo_thread]: oldest word. *)
    ; rx_tag : 'a [@bits 2]
    ; tx_full : 'a (** TX FIFO of [fifo_thread] is full. *)
    ; imem_rdata : 'a [@bits 16]
    ; status_extra : 'a [@bits 16]
    (** Unused for now: later steps' status words go here. *)
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { reply : 'a [@bits H.word_bits]
    ; cfg_enable : 'a
    ; cfg_thread : 'a [@bits thread_bits]
    ; cfg_address : 'a [@bits 16]
    ; cfg_data : 'a [@bits 16]
    ; imem_men : 'a
    ; imem_wen : 'a
    ; imem_ren : 'a
    ; imem_addr : 'a [@bits imem_addr_bits]
    ; imem_din : 'a [@bits 16]
    ; fifo_thread : 'a [@bits thread_bits]
    ; tx_push : 'a
    ; tx_data : 'a [@bits 16]
    ; tx_tag : 'a [@bits 2]
    ; rx_pop : 'a
    ; flags : 'a [@bits 2]
    }
  [@@deriving hardcaml]
end

module Phase = struct
  type t =
    | Header
    | Address
    | Data
    | Done
  [@@deriving sexp_of, compare, enumerate]
end

let field (hi, lo) s = select s hi lo

let create (_scope : Scope.t) (i : _ I.t) : _ O.t =
  let open Always in
  let spec = Reg_spec.create ~clock:i.clock ~clear:i.clear () in
  let r w = Variable.reg spec ~width:w in
  let phase = State_machine.create (module Phase) spec in
  (* Transfer *)
  let thread = r thread_bits in
  let dest = r 2 in
  let is_read = r 1 in
  let length = r 10 in
  let addr = r 16 in
  let remaining = r 10 in
  (* FIFO tag words *)
  let group_pos = r 3 in
  let need_tag = r 1 in
  (* Tag word: the tags of the current write group, or the tags collected for the
     next read tag word. A transfer is either a read or a write, so 1 register. *)
  let tags = r 16 in
  let tagword_next = r 1 in
  (* Read pipeline *)
  let next_out = r 16 in
  let fetch = r 1 in
  let imem_wait = r 2 in
  (* Outputs (all registered) *)
  (* Write address and data, shared by the configuration, SRAM and FIFO ports: only 1
     of them is written per word. Configuration data has its own copy: it fans out to
     every configuration flip-flop (1,161), and on the shared net that load slowed the
     SRAM's data pins past their slew limit in the GDS run. *)
  let waddr = r 16 in
  let wdata = r 16 in
  let cfg_wdata = r 16 in
  let cfg_enable = r 1 in
  let imem_wen = r 1 in
  let imem_ren = r 1 in
  let tx_push = r 1 in
  let tx_tag = r 2 in
  let rx_pop = r 1 in
  let flags = r 2 in
  let dest_is code = dest.value ==:. code in
  let in_imem a = a <:. H.imem_limit in
  let min_ a b = mux2 (b <: a) b a in
  (* Count word for a read whose address word is completing now. *)
  let count =
    let a = i.word in
    let len = uresize length.value 17 in
    let limit n = mux2 (a <:. n) (min_ len (of_int ~width:17 n -: uresize a 17)) (zero 17) in
    mux
      dest.value
      [ (* FIFO *) min_ len (uresize i.rx_available 17)
      ; (* config *) zero 17
      ; (* SRAM *) limit H.imem_limit
      ; (* status *) limit H.status_words
      ]
    |> Fn.flip uresize 10
  in
  let header_word = i.word in
  let status_word a =
    mux2
      (a ==:. H.status_chip_id)
      (of_int ~width:16 H.chip_id)
      (mux2 (a ==:. H.status_flags) (uresize flags.value 16) i.status_extra)
  in
  let tag_of_hold = mux group_pos.value (List.init 8 ~f:(fun k -> select tags.value (2 * k + 1) (2 * k))) in
  let set_tag w pos t =
    concat_msb (List.init 8 ~f:(fun k -> mux2 (pos ==:. 7 - k) t (select w (2 * (7 - k) + 1) (2 * (7 - k)))))
  in
  compile
    [ (* Single-cycle pulses *)
      cfg_enable <--. 0
    ; imem_wen <--. 0
    ; imem_ren <--. 0
    ; tx_push <--. 0
    ; rx_pop <--. 0
    ; fetch <--. 0
    ; imem_wait <-- sll imem_wait.value 1
    ; when_ (msb imem_wait.value) [ next_out <-- i.imem_rdata ]
    ; if_
        ~:(i.active)
        [ (* A write that stops early. Reads may stop at any time. *)
          when_
            (phase.is Address |: (phase.is Data &: ~:(is_read.value)))
            [ flags <-- (flags.value |: of_int ~width:2 (1 lsl H.flag_aborted)) ]
        ; phase.set_next Header
        ]
        [ phase.switch
            [ ( Header
              , [ when_
                    i.word_done
                    [ thread <-- field H.thread_field header_word
                    ; dest <-- field H.dest_field header_word
                    ; is_read <-- field H.read_field header_word
                    ; length <-- field H.length_field header_word
                    ; remaining <-- field H.length_field header_word
                    ; group_pos <--. 0
                    ; need_tag <--. 1
                    ; tags <--. 0
                    ; tagword_next <--. 0
                    ; next_out <--. 0
                    ; phase.set_next Address
                    ]
                ] )
            ; ( Address
              , [ when_
                    i.word_done
                    [ addr <-- i.word
                    ; when_ is_read.value [ remaining <-- count; fetch <--. 1 ]
                    ; phase.set_next Data
                    ]
                ] )
            ; ( Data
              , [ if_
                    is_read.value
                    [ (* Reads: each boundary loads next_out (see [reply]) and fetches
                         the word after it. *)
                      when_ i.word_done [ fetch <--. 1 ]
                    ; when_
                        fetch.value
                        [ if_
                            tagword_next.value
                            [ next_out <-- tags.value; tags <--. 0; tagword_next <--. 0 ]
                          @@ elif
                               (remaining.value ==:. 0)
                               [ next_out <--. 0 ]
                               [ remaining <-- remaining.value -:. 1
                               ; addr <-- addr.value +:. 1
                               ; if_
                                   (dest_is H.dest_sram)
                                   [ imem_ren <--. 1
                                   ; waddr <-- addr.value
                                   ; imem_wait <--. 1
                                   ]
                                 @@ elif
                                      (dest_is H.dest_status)
                                      [ next_out <-- status_word addr.value ]
                                      [ (* FIFO *)
                                        next_out <-- i.rx_data
                                      ; rx_pop <--. 1
                                      ; tags <-- set_tag tags.value group_pos.value i.rx_tag
                                      ; group_pos <-- group_pos.value +:. 1
                                      ; when_
                                          (group_pos.value ==:. 7 |: (remaining.value ==:. 1))
                                          [ tagword_next <--. 1; group_pos <--. 0 ]
                                      ]
                               ]
                        ]
                    ]
                    [ (* Writes *)
                      when_
                        (i.word_done &: (remaining.value <>:. 0))
                        [ if_
                            (dest_is H.dest_fifo &: need_tag.value)
                            [ tags <-- i.word; need_tag <--. 0 ]
                            [ remaining <-- remaining.value -:. 1
                            ; addr <-- addr.value +:. 1
                            ; when_ (remaining.value ==:. 1) [ phase.set_next Done ]
                            ; if_
                                (dest_is H.dest_config)
                                [ cfg_enable <--. 1; waddr <-- addr.value; cfg_wdata <-- i.word ]
                              @@ elif
                                   (dest_is H.dest_sram)
                                   [ when_
                                       (in_imem addr.value)
                                       [ imem_wen <--. 1; waddr <-- addr.value; wdata <-- i.word ]
                                   ]
                              @@ elif
                                   (dest_is H.dest_status)
                                   [ when_
                                       (addr.value ==:. H.status_flags)
                                       [ flags <-- (flags.value &: ~:(sel_bottom i.word 2)) ]
                                   ]
                                   [ (* FIFO *)
                                     if_
                                       i.tx_full
                                       [ flags
                                         <-- (flags.value
                                              |: of_int ~width:2 (1 lsl H.flag_tx_overflow))
                                       ]
                                       [ tx_push <--. 1; wdata <-- i.word; tx_tag <-- tag_of_hold ]
                                   ; group_pos <-- group_pos.value +:. 1
                                   ; when_ (group_pos.value ==:. 7) [ need_tag <--. 1 ]
                                   ]
                            ]
                        ]
                    ; when_ (remaining.value ==:. 0) [ phase.set_next Done ]
                    ]
                ] )
            ; Done, []
            ]
        ]
    ];
  let reply =
    mux2 (phase.is Address &: is_read.value) (uresize count 16) next_out.value
  in
  { reply
  ; cfg_enable = cfg_enable.value
  ; cfg_thread = thread.value
  ; cfg_address = waddr.value
  ; cfg_data = cfg_wdata.value
  ; imem_men = imem_wen.value |: imem_ren.value
  ; imem_wen = imem_wen.value
  ; imem_ren = imem_ren.value
  ; imem_addr = sel_bottom waddr.value imem_addr_bits
  ; imem_din = wdata.value
  ; fifo_thread = thread.value
  ; tx_push = tx_push.value
  ; tx_data = wdata.value
  ; tx_tag = tx_tag.value
  ; rx_pop = rx_pop.value
  ; flags = flags.value
  }
;;
