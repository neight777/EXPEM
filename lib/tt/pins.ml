(** The fixed Tiny Tapeout user-project pin interface.

    Field names are the Verilog port names TT expects, so do not rename them. Every port
    is emitted even when the design leaves it unused (Hardcaml adds phantom inputs). *)

open! Core
open Hardcaml

module I = struct
  type 'a t =
    { clk : 'a (** Clock, see [CLOCK_PERIOD] in src/config.json. *)
    ; rst_n : 'a (** Active-low reset. *)
    ; ena : 'a (** High whenever the design is powered; usually ignored. *)
    ; ui_in : 'a [@bits 8] (** Dedicated inputs. *)
    ; uio_in : 'a [@bits 8] (** Bidirectional pins: input path. *)
    }
  [@@deriving hardcaml]
end

module O = struct
  type 'a t =
    { uo_out : 'a [@bits 8] (** Dedicated outputs. *)
    ; uio_out : 'a [@bits 8] (** Bidirectional pins: output path. *)
    ; uio_oe : 'a [@bits 8] (** Bidirectional pins: output enable (1 = output). *)
    }
  [@@deriving hardcaml]
end

(** The shape of a full TT design: everything below the pins. *)
type create = Scope.t -> Signal.t I.t -> Signal.t O.t
