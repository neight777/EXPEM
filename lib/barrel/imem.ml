(* Instruction SRAM wrapper.
   Plan: board 3 and 9, roadmap step 4.

   Wraps an Ihp.Sram macro (256 x 16 estimate). Host writes, core reads. Mind the read latency. *)
