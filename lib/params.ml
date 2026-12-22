(* Chip parameters.
   Plan: board 2, roadmap steps 0 and 14.

   Thread count, full and lite unit counts, register count, FIFO depths, SRAM sizes.
   Step 14 synthesizes variants of these. *)

(* Core (docs/design.md sections 3 and 4) *)
let threads = 8
let slots = 16
let max_slots_per_thread = 4
let min_slot_spacing = 4
let registers = 4
let reg_width = 16
let shift_reg_width = 32

let imem_words = 256

let data_mem_words = 64

(* Data SRAM: data memory + storage of all FIFOs. Placeholder until step 9; it sets the
   width of the address fields in the data SRAM map (Config.Regmap). Power of 2. *)
let data_sram_words = 512

(* Pins (docs/design.md section 7): numbered 0-7 inputs, 8-15 outputs, 16-23 bidir. *)
let pins_in = 8
let pins_out = 8
let pins_bidir = 8
let pins = pins_in + pins_out + pins_bidir

(* I/O units *)
let full_units = 4
let lite_units = 4
