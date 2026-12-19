(* ISA definition: the single source of truth.
   Plan: board 19, roadmap step 1.

   The 2 instruction formats (I/O, compute), the 3-bit opcodes, every operand field
   and its width, MOV ports, FIFO tags, JMP conditions and flags. encode.ml,
   decode.ml, model.ml and the assembler (asm/) all derive from this file. *)
