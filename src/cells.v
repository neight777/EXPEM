`default_nettype none

// IHP standard cells that the Hardcaml design instantiates by name.
// Synthesis takes them from the PDK library, so they are black boxes here.
// RTL simulation (SIM defined, see test/Makefile) gets a behavioural model instead;
// gate level simulation uses the PDK's own cell models and does not read this file.

`ifdef SIM
// Integrated clock gate: GATE is latched while CLK is low, so GCLK never glitches.
module sg13cmos5l_lgcp_1 (
    output wire GCLK,
    input  wire GATE,
    input  wire CLK
);
  reg enabled;
  always @(CLK or GATE) if (!CLK) enabled = GATE;
  assign GCLK = CLK & enabled;
endmodule
`else
/* verilator lint_off UNDRIVEN */
/* verilator lint_off UNUSEDSIGNAL */
(* blackbox *)
module sg13cmos5l_lgcp_1 (
    output wire GCLK,
    input  wire GATE,
    input  wire CLK
);
endmodule
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on UNDRIVEN */
`endif
