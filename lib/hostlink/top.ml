(* Host link top.
   Plan: board 8 and 16, roadmap step 2.

   SPI target -> transfer controller -> configuration, instruction SRAM, FIFOs, status.
   Works from reset with no configuration (boot mode, 1 lane). header.ml defines the
   transfer format and the pins. *)

open! Core
open Hardcaml

module I = struct
  type 'a t =
    { clock : 'a
    ; clear : 'a
    ; sck : 'a
    ; cs_n : 'a
    ; mosi : 'a
    ; rx_available : 'a [@bits 10]
    ; rx_data : 'a [@bits 16]
    ; rx_tag : 'a [@bits 2]
    ; tx_full : 'a
    ; imem_rdata : 'a [@bits 16]
    ; status_extra : 'a [@bits 16]
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { miso : 'a
    ; burst : 'a Burst.O.t [@rtlprefix "b_"]
    }
  [@@deriving hardcaml]
end

let create scope (i : _ I.t) : _ O.t =
  let reply = Signal.wire Header.word_bits in
  let spi =
    Spi_target.create
      scope
      { clock = i.clock; clear = i.clear; sck = i.sck; cs_n = i.cs_n; mosi = i.mosi; reply }
  in
  let burst =
    Burst.create
      scope
      { clock = i.clock
      ; clear = i.clear
      ; active = spi.active
      ; word_done = spi.word_done
      ; word = spi.word
      ; rx_available = i.rx_available
      ; rx_data = i.rx_data
      ; rx_tag = i.rx_tag
      ; tx_full = i.tx_full
      ; imem_rdata = i.imem_rdata
      ; status_extra = i.status_extra
      }
  in
  Signal.(reply <== burst.reply);
  { miso = spi.miso; burst }
;;
