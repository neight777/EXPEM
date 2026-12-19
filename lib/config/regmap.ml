(* Configuration register map: the single source of truth.
   Plan: board 9 (config image table), roadmap step 3.

   Slot table, thread start addresses and initial registers, pin config and roles,
   frame formats A/B, common and full-unit block modes, host link, FIFO routing,
   data SRAM map. The RTL (registers.ml) and the assembler's config image both use it. *)
