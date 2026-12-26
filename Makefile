REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

BUILD_ROOT := $(REPO_ROOT)/build
SIM_BUILD := $(BUILD_ROOT)/sim-$(TB)
REPORT := $(SIM_BUILD)/report.txt

# Which SV testbench to build/run (module name == file stem under tb/).
TB ?= test_add_fp32
TB_DIR ?= fma_test
TB_SRC := $(REPO_ROOT)/tb/$(TB_DIR)/$(TB).sv

FILELIST := $(REPO_ROOT)/rtl/design.f

RTL_SRCS := $(shell grep -v '^\s*\#' $(FILELIST) | grep -v '^\s*$$' | grep -v '^+' | sed 's|^|$(REPO_ROOT)/|')

LZ4_PREFIX := $(shell brew --prefix lz4 2>/dev/null)

VERILATOR ?= verilator
VERILATOR_FLAGS := \
	--binary \
	--timing \
	--trace \
	--trace-fst \
	--trace-structs \
	--top-module $(TB) \
	+incdir+$(REPO_ROOT) \
	-Mdir $(SIM_BUILD) \
	-o Vsim \
	+define+TESTMODE \
	-Wno-PINMISSING \
	-Wno-TIMESCALEMOD \
	-CFLAGS "-std=c++17 -I$(LZ4_PREFIX)/include" \
	-LDFLAGS "-L$(LZ4_PREFIX)/lib -llz4"

.PHONY: all sim view clean clean-all

all: sim

# Always rebuild and rerun the selected SystemVerilog testbench.
sim:
	@test -f $(TB_SRC) || (echo "ERROR: testbench source not found: $(TB_SRC)" >&2; exit 1)
	@mkdir -p $(SIM_BUILD)
	$(VERILATOR) $(VERILATOR_FLAGS) $(RTL_SRCS) $(TB_SRC)
	cd $(SIM_BUILD) && ./Vsim +REPORT=$(REPORT)
	@test -f $(SIM_BUILD)/dump.fst || (echo "ERROR: expected waveform $(SIM_BUILD)/dump.fst was not produced" >&2; exit 1)

view: sim
	surfer $(SIM_BUILD)/dump.fst

clean:
	rm -rf $(SIM_BUILD)

clean-all:
	rm -rf $(BUILD_ROOT)
