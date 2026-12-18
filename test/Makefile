# cocotb testbench for the generated Verilog (RTL) and the gate-level netlist (GATES=yes).
# Run from the repo root with `make test-cocotb` / `make gl-test`, or here with `make`.
# See https://docs.cocotb.org/en/stable/quickstart.html for more info.
#
# Nothing here needs editing when the design grows: the top module and the source
# list come from info.yaml, and every test.py / test_*.py module in this directory runs.

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
PROJECT_DIR := $(abspath $(CURDIR)/..)
SRC_DIR = $(PROJECT_DIR)/src
TT_PROJECT = python3 $(PROJECT_DIR)/scripts/tt_project.py --root $(PROJECT_DIR)
TOP_MODULE := $(shell $(TT_PROJECT) top)

# Behavioural models of hard macros (e.g. the IHP SRAM), for RTL and gate level
# simulation. SIM also skips their black-box declarations in src/ (e.g. sram_bb.v).
MACRO_MODELS := $(wildcard $(CURDIR)/sram_model/*.v)
ifneq ($(MACRO_MODELS),)
VERILOG_SOURCES += $(MACRO_MODELS)
COMPILE_ARGS += -DFUNCTIONAL -DSIM
endif

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD				= sim_build/rtl-$(SIM)
PROJECT_SOURCES := $(shell $(TT_PROJECT) sources)
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

# Gate level simulation:
SIM_BUILD				= sim_build/gl-$(SIM)
COMPILE_ARGS    += -DGL_TEST
ifeq ($(MACRO_MODELS),)
COMPILE_ARGS    += -DFUNCTIONAL
COMPILE_ARGS    += -DSIM
endif
# Cell models for the PDK in $(PDK) (ihp-sg13cmos5l or ihp-sg13g2), e.g. sg13cmos5l_stdcell.v
PDK ?= ihp-sg13cmos5l
PDK_CELL_PREFIX = $(patsubst ihp-%,%,$(PDK))
PDK_LIBS_REF = $(PDK_ROOT)/$(PDK)/libs.ref
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_io/verilog/$(PDK_CELL_PREFIX)_io.v
# Newer PDK versions ship the UDP (user-defined primitive) models in a separate file
VERILOG_SOURCES += $(wildcard $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_udp.v)
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_stdcell.v

# this gets copied in by the GDS action workflow (or `make gl-test` locally)
VERILOG_SOURCES += $(CURDIR)/gate_level_netlist.v

endif

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR)
# tb.v instantiates `TT_TOP, so it never needs editing when top_module changes:
COMPILE_ARGS 		+= -DTT_TOP=$(TOP_MODULE)

ifeq ($(SIM),verilator)
# tb.v uses delays and $dumpfile; Verilator needs timing support and tracing for that.
# FST tracing needs lz4 headers in some Verilator builds, so VCD is the default here.
EXTRA_ARGS += --timing --trace-structs -Wno-fatal
ifeq ($(VERILATOR_FST),1)
EXTRA_ARGS += --trace-fst
else
EXTRA_ARGS += --trace -DTB_VCD
endif
endif

# Include the testbench sources:
VERILOG_SOURCES += $(CURDIR)/tb.v
TOPLEVEL = tb

# Every test.py / test_*.py in this directory, comma separated, without .py:
comma := ,
empty :=
space := $(empty) $(empty)
COCOTB_TEST_MODULES ?= $(subst $(space),$(comma),$(sort $(basename $(notdir $(wildcard $(CURDIR)/test.py $(CURDIR)/test_*.py)))))

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim
