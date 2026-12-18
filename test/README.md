# Testbench for your Tiny Tapeout project

There are two layers of tests:

- `test/hardcaml/`: OCaml Cyclesim expect tests that run straight on the Hardcaml design
  (`make test-hardcaml` or `dune test`, then `dune promote` to accept new output). They are fast,
  so test behaviour here.
- `test/` (this directory): [cocotb](https://docs.cocotb.org/en/stable/) tests that drive the TT
  pins of the generated Verilog. The same tests also run on the gate-level netlist after
  hardening, so keep them at pin level.

`tb.v` instantiates the top module through the `` `TT_TOP `` macro. The Makefile sets it from
`top_module` in `info.yaml` and takes the source list from there too, so neither file needs
editing as the design changes. Every `test.py` and `test_*.py` here runs.

## Running the tests

From the repo root (this regenerates the Verilog first):

```sh
make test-cocotb                # Icarus Verilog (the default, as in CI)
make test-cocotb SIM=verilator  # Verilator
```

Or from this directory, against whatever is currently in `src/`:

```sh
make -B
```

## Gate level simulation

After `make gds submission` (with `PDK_ROOT` pointing at the installed PDK):

```sh
make gl-test
```

This copies `tt_submission/<top_module>.v` to `test/gate_level_netlist.v` and runs
`make GATES=yes` here. In CI, the `gl_test` job of the gds workflow does the same.

## How to view the waveform file

Run `make waves` from the repo root, or open `tb.fst` (Icarus) / `tb.vcd` (Verilator) in
[Surfer](https://surfer-project.org/) or GTKWave:

```sh
gtkwave tb.fst tb.gtkw
```
