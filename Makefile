# EXPEM: Hardcaml -> Verilog -> simulation -> GDS for Tiny Tapeout (IHP).
#
#   make verilog       render the Hardcaml design (lib/) to src/<top_module>.v
#   make test          OCaml Cyclesim tests + cocotb tests on the generated Verilog
#   make gds           harden with LibreLane via tt-support-tools (Nix or Docker; `make tt-setup` first)
#   make help          list every target
#
# Configuration lives in info.yaml (top module, pinout, tiles) and src/config.json
# (LibreLane settings). Nothing in this Makefile needs editing as the design grows.

SHELL := bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

# Use the project virtualenv if `make venv` created one.
ifneq ($(wildcard .venv/bin/python),)
export PATH := $(CURDIR)/.venv/bin:$(PATH)
export VIRTUAL_ENV := $(CURDIR)/.venv
PYTHON ?= $(CURDIR)/.venv/bin/python
else
PYTHON ?= python3
endif

# Tiny Tapeout settings
PDK ?= ihp-sg13cmos5l# or ihp-sg13g2; keep in step with .github/workflows/gds.yaml
TT_ARGS = --pdk $(PDK)
TT_TOOLS_REPO ?= https://github.com/TinyTapeout/tt-support-tools
TT_TOOLS_REF ?= main
LIBRELANE_VERSION ?= 3.1.0rc1# what tt-gds-action uses for ihp-sg13cmos5l

# GDS toolchain. tt-support-tools runs from its own Python 3.12 venv in .ttsetup/
# (made with uv, so nothing is installed system-wide). LibreLane and the EDA tools
# (Yosys, OpenROAD, Magic, KLayout, Netgen) come from one of:
#   nix    - LibreLane's Nix dev shell; needs no Docker or root (default when nix exists)
#   docker - LibreLane's Docker image
# Override with GDS_RUNNER=nix|docker.
GDS_RUNNER ?= auto
LIBRELANE_FLAKE ?= github:librelane/librelane/$(LIBRELANE_VERSION)
NIX ?= $(firstword $(shell command -v nix) $(wildcard /nix/var/nix/profiles/default/bin/nix))
DOCKER ?= $(shell command -v docker)
ifeq ($(GDS_RUNNER),auto)
ifneq ($(NIX),)
GDS_RUNNER := nix
else ifneq ($(DOCKER),)
GDS_RUNNER := docker
else
GDS_RUNNER := none
endif
endif

TT_SETUP := .ttsetup
TT_VENV := $(TT_SETUP)/venv
UV := $(TT_SETUP)/uv/bin/uv
UV_ENV = UV_PYTHON_INSTALL_DIR=$(CURDIR)/$(TT_SETUP)/pythons UV_CACHE_DIR=$(CURDIR)/$(TT_SETUP)/uv-cache
# tt_tool and the tools it calls (yowasp-yosys, klayout) from the venv:
TT_TOOL = PATH="$(CURDIR)/$(TT_VENV)/bin:$$PATH" python tt/tt_tool.py
# Steps that run LibreLane. With --no-venv, tt_tool drops .../venv/... from PATH so that
# `python -m librelane` uses the Nix shell's Python, which has LibreLane installed.
ifeq ($(GDS_RUNNER),nix)
TT_FLOW = $(NIX) develop $(LIBRELANE_FLAKE) --command bash -c 'PATH="$(CURDIR)/$(TT_VENV)/bin:$$PATH" python tt/tt_tool.py $(1) $(TT_ARGS) --no-docker --no-venv'
else
TT_FLOW = $(TT_TOOL) $(1) $(TT_ARGS)
endif
# PDK for the gate-level test: PDK_ROOT if set, else the version the GDS was built with
# (tt_submission/pdk.json) from LibreLane's ciel store, ~/.ciel/ciel/<family>/versions/<hash>.
GL_PDK_VERSION = $(shell python3 -c "import json; print(json.load(open('tt_submission/pdk.json'))['PDK_VERSION'])" 2>/dev/null)
GL_PDK_ROOT = $(or $(PDK_ROOT),$(if $(GL_PDK_VERSION),$(firstword $(wildcard $(HOME)/.ciel/ciel/*/versions/$(GL_PDK_VERSION)))),$(HOME)/.ciel)
# The IHP cell models need Icarus 13 (as TT's CI uses): older versions leave every
# flip-flop at X. `make tt-setup` keeps the Nix shell's Icarus 13 in .ttsetup/iverilog.
GL_PATH = $(if $(wildcard $(TT_SETUP)/iverilog/bin/vvp),$(CURDIR)/$(TT_SETUP)/iverilog/bin:)$(if $(wildcard $(TT_VENV)/bin/python),$(CURDIR)/$(TT_VENV)/bin:)
PRECHECK_VENV := $(TT_SETUP)/precheck-venv

# Simulation settings
SIM ?= icarus# or verilator
WAVES_VIEWER ?= $(shell command -v surfer || command -v gtkwave || echo surfer)

TT_PROJECT = $(PYTHON) scripts/tt_project.py
TOP := $(shell $(TT_PROJECT) top)
GENERATED := src/$(TOP).v
SOURCES = $(addprefix src/,$(shell $(TT_PROJECT) sources))

DUNE ?= dune

##@ Design

.PHONY: build
build: ## Compile the OCaml design, generator and tests
	$(DUNE) build

.PHONY: verilog
verilog: ## Generate src/<top_module>.v from Hardcaml and update info.yaml source_files
	$(DUNE) build bin/generate.exe
	$(DUNE) exec --no-build -- bin/generate.exe -o $(GENERATED)
	$(TT_PROJECT) sync-sources $(TOP).v

.PHONY: verilog-flat
verilog-flat: ## Same as verilog, but inline every sub-module into the top module
	$(DUNE) build bin/generate.exe
	$(DUNE) exec --no-build -- bin/generate.exe -flatten -o $(GENERATED)
	$(TT_PROJECT) sync-sources $(TOP).v

.PHONY: check-verilog
check-verilog: ## Fail if the Verilog in src/ is stale (used by CI)
	$(DUNE) build bin/generate.exe
	$(DUNE) exec --no-build -- bin/generate.exe -check -o $(GENERATED)

.PHONY: lint
# -Wno-COMBDLY: Hardcaml prints every multi-way mux as a case statement with '<=' in
# always @*. Each branch makes 1 assignment, so it behaves exactly like '='.
lint: verilog ## Lint the generated Verilog with Verilator (as LibreLane does)
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-COMBDLY \
	  -Isrc --top-module $(TOP) $(SOURCES)

.PHONY: fmt
fmt: ## Format OCaml sources (needs ocamlformat)
	$(DUNE) fmt

##@ Simulation

.PHONY: test
test: test-hardcaml test-cocotb ## Run all tests

.PHONY: test-hardcaml
test-hardcaml: ## OCaml Cyclesim expect tests (test/hardcaml); `dune promote` accepts new output
	@# *.opam is generated from dune-project; refresh it so editing dune-project never
	@# fails the tests. Only the opam file is promoted, never expect-test output.
	@$(DUNE) build @runtest >/dev/null 2>&1 || true
	@$(DUNE) promote $(wildcard *.opam) >/dev/null 2>&1 || true
	$(DUNE) test

.PHONY: test-cocotb
test-cocotb: verilog ## cocotb tests (test/*.py) on the generated Verilog; SIM=icarus|verilator
	rm -f test/results.xml
	$(MAKE) -C test SIM=$(SIM)
	$(PYTHON) -m cocotb_tools.check_results test/results.xml

.PHONY: waves
waves: ## Open the last cocotb waveform (test/tb.fst, or test/tb.vcd from Verilator)
	$(WAVES_VIEWER) $$(ls -t test/tb.fst test/tb.vcd 2>/dev/null | head -1) &

.PHONY: gl-test
gl-test: ## cocotb tests on the gate-level netlist from `make gds submission`
	@test -d "$(GL_PDK_ROOT)/$(PDK)" || { echo "No $(PDK) in $(GL_PDK_ROOT): run 'make gds' or set PDK_ROOT"; exit 1; }
	@test -f tt_submission/$(TOP).v || { echo "No netlist: run 'make gds submission' first"; exit 1; }
	cp tt_submission/$(TOP).v test/gate_level_netlist.v
	rm -f test/results.xml
	$(MAKE) -C test clean
	PATH="$(GL_PATH)$$PATH" $(MAKE) -C test GATES=yes PDK=$(PDK) PDK_ROOT=$(GL_PDK_ROOT) SIM=icarus
	PATH="$(GL_PATH)$$PATH" python -m cocotb_tools.check_results test/results.xml

##@ GDS (Tiny Tapeout flow)

tt/tt_tool.py:
	git clone --depth 1 -b $(TT_TOOLS_REF) $(TT_TOOLS_REPO) tt

$(UV):
	python3 -m pip install -q --target $(TT_SETUP)/uv uv

$(TT_VENV)/.installed: tt/tt_tool.py tt/requirements.txt | $(UV)
	$(UV_ENV) $(UV) venv -q --allow-existing --python 3.12 $(TT_VENV)
	$(UV_ENV) $(UV) pip install -q --python $(TT_VENV)/bin/python \
	  -r tt/requirements.txt -r test/requirements.txt librelane==$(LIBRELANE_VERSION)
	touch $@

# The precheck pins newer KLayout than tt-support-tools, so it gets its own venv.
$(PRECHECK_VENV)/.installed: tt/precheck/requirements.txt | $(UV)
	$(UV_ENV) $(UV) venv -q --allow-existing --python 3.12 $(PRECHECK_VENV)
	$(UV_ENV) $(UV) pip install -q --python $(PRECHECK_VENV)/bin/python -r tt/precheck/requirements.txt
	touch $@

.PHONY: tt-setup
tt-setup: $(TT_VENV)/.installed $(PRECHECK_VENV)/.installed ## Fetch tt-support-tools, venvs and LibreLane (GDS_RUNNER)
ifeq ($(GDS_RUNNER),nix)
	$(NIX) develop $(LIBRELANE_FLAKE) --command python -m librelane --version
	$(NIX)-store --add-root $(TT_SETUP)/iverilog -r $$($(NIX) develop $(LIBRELANE_FLAKE) \
	  --command bash -c 'dirname $$(dirname $$(readlink -f $$(command -v vvp)))' | tail -1) >/dev/null
	$(TT_SETUP)/iverilog/bin/vvp -V | head -1
else ifeq ($(GDS_RUNNER),docker)
	@echo "LibreLane will pull its Docker image on the first 'make gds'."
else
	@echo "Neither nix nor docker found: install Nix (https://librelane.readthedocs.io) or Docker."; exit 1
endif

.PHONY: tt-update
tt-update: tt/tt_tool.py ## Pull the latest tt-support-tools (re-run tt-setup afterwards)
	git -C tt pull --ff-only

.PHONY: git-check
git-check:
	@git rev-parse --verify -q HEAD >/dev/null 2>&1 || { \
	  echo "tt_tool records the git commit in the GDS, so it needs a repository with a commit:"; \
	  echo "  git init && git add -A && git commit -m 'Initial commit'"; exit 1; }

.PHONY: user-config
user-config: verilog $(TT_VENV)/.installed ## Create src/user_config.json from info.yaml
	$(TT_TOOL) --create-user-config $(TT_ARGS)

.PHONY: gds
gds: git-check user-config ## Generate Verilog and harden it to GDS with LibreLane (results in runs/wokwi)
	$(call TT_FLOW,--harden)
	$(TT_TOOL) --print-warnings $(TT_ARGS)
	$(TT_TOOL) --print-stats $(TT_ARGS)
	@echo
	@echo "GDS done: runs/wokwi/final/gds/$(TOP).gds (logs in runs/wokwi/)"
	@echo "Next: make submission gl-test precheck   (then 'make png' or 'make klayout' to look at it)"

.PHONY: stats
stats: $(TT_VENV)/.installed ## Print routing, cell usage and warnings for the last GDS run
	$(TT_TOOL) --print-stats $(TT_ARGS)
	$(TT_TOOL) --print-cell-category $(TT_ARGS)
	$(TT_TOOL) --print-warnings $(TT_ARGS)

.PHONY: submission
submission: $(TT_VENV)/.installed ## Collect GDS, LEF and netlist into tt_submission/
	$(TT_TOOL) --create-tt-submission $(TT_ARGS)

.PHONY: png
png: $(TT_VENV)/.installed ## Render the last GDS to gds_render.png
	$(TT_TOOL) --create-png $(TT_ARGS)

.PHONY: precheck
precheck: $(PRECHECK_VENV)/.installed ## Run the Tiny Tapeout precheck on tt_submission/ (in its own Nix shell)
	@test -f tt_submission/$(TOP).gds || { echo "No submission: run 'make gds submission' first"; exit 1; }
	@test -d "$(GL_PDK_ROOT)/$(PDK)" || { echo "No $(PDK) in $(GL_PDK_ROOT): set PDK_ROOT"; exit 1; }
	cd tt/precheck && $(if $(NIX),$(NIX)-shell -I nixpkgs=flake:nixpkgs default.nix --run,bash -c) \
	  'PDK_ROOT=$(GL_PDK_ROOT) PDK=$(PDK) PATH="$(CURDIR)/$(PRECHECK_VENV)/bin:$$PATH" \
	   python precheck.py --tech $(PDK) --gds $(CURDIR)/tt_submission/$(TOP).gds'

.PHONY: docs
docs: $(TT_VENV)/.installed ## Check docs/info.md and build the datasheet PDF
	$(TT_TOOL) --check-docs $(TT_ARGS)
	$(TT_TOOL) --create-pdf $(TT_ARGS)

.PHONY: klayout
klayout: $(TT_VENV)/.installed ## Open the last GDS in KLayout
	$(call TT_FLOW,--open-in-klayout)

##@ Setup

.PHONY: deps
deps: deps-ocaml deps-python ## Install OCaml and Python dependencies

.PHONY: deps-ocaml
deps-ocaml: ## Install OCaml dependencies from dune-project into the current opam switch
	opam install . --deps-only --with-test -y

.PHONY: deps-python
deps-python: ## Install cocotb and pytest (test/requirements.txt)
	$(PYTHON) -m pip install -r test/requirements.txt

.PHONY: venv
venv: | $(UV) ## Create .venv (Python 3.12, via uv) with cocotb; every target then uses it
	$(UV_ENV) $(UV) venv -q --python 3.12 .venv
	$(UV_ENV) $(UV) pip install -q --python .venv/bin/python -r test/requirements.txt

##@ Housekeeping

.PHONY: clean
clean: ## Remove build and simulation outputs (keeps src/ and the GDS run)
	$(DUNE) clean
	-$(MAKE) -C test clean >/dev/null 2>&1
	rm -rf test/sim_build test/__pycache__ test/results.xml test/*.fst test/*.vcd test/gate_level_netlist.v

.PHONY: distclean
distclean: clean ## Also remove GDS runs, the submission, tt-support-tools and .ttsetup
	rm -rf runs tt_submission tt $(TT_SETUP) gds_render.png src/user_config.json src/config_merged.json

.PHONY: info
info: ## Show the resolved configuration
	@echo "top module : $(TOP)"
	@echo "sources    : $(SOURCES)"
	@echo "PDK        : $(PDK)"
	@echo "simulator  : $(SIM)"
	@echo "python     : $(PYTHON)"
	@echo "GDS runner : $(GDS_RUNNER) (LibreLane $(LIBRELANE_VERSION))"

.PHONY: help
help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"} \
	  /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } \
	  /^[a-zA-Z_-]+:.*##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
