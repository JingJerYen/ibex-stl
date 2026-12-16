# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# The paths of this machine, if its owner wrote them down: local.mk.example.
-include local.mk

# Where the Ibex sources are, and where everything that gets built goes.
IBEX_ROOT ?= $(abspath ../ibex)
BUILD     ?= $(abspath ../ibex-build)
export IBEX_ROOT

# The configuration of the core, by its name in Ibex's ibex_configs.yaml. What
# is built for `small` is in $(BUILD) itself, for any other in a directory of
# its name in there.
CONFIG ?= small
OUT    := $(BUILD)$(if $(filter-out small,$(CONFIG)),/$(CONFIG))

VERILATOR ?= verilator
CROSS     ?= riscv64-unknown-elf-
PYTHON    ?= python3
ifdef YOSYS
export YOSYS
endif
ifdef STL_SOLVER
export STL_SOLVER
endif

# One simulator per SIM name. A simulator built with VLT=<file> has the
# signals that file marks `forceable`; without it nothing can be injected.
# With NETLIST=<file> the core below the testbench is that gate netlist
# instead of the RTL, and CELLS=<file> has the models of its cells (doc/gate.md).
SIM ?= golden
VLT ?=
NETLIST ?=
CELLS ?=

SIM_DIR := $(OUT)/sim/$(SIM)
SIM_BIN := $(SIM_DIR)/Vstl_tb

# Parallel compile jobs for one simulator; 0 lets Verilator use every core.
VJOBS ?= 0

# --no-assert: a fault drives the design into states its assertions and
# `unique case` checks rule out, and those would stop the simulation.
VFLAGS := --cc --exe --build -j $(VJOBS) --vpi --top-module stl_tb \
          -O3 --x-assign 0 --x-initial 0 --no-assert -Wno-fatal \
          -CFLAGS "-O2 -std=c++17 -I$(abspath sw/common)"

# Every field of the configuration, as a macro for tb/stl_core.sv. The flow
# reads it the same way (flow/stlflow/config.py).
CORE_CONFIGS := $(IBEX_ROOT)/ibex_configs.yaml
CORE_FIELDS   = $(shell $(PYTHON) $(IBEX_ROOT)/util/ibex_config.py \
                  --config_filename $(CORE_CONFIGS) $(CONFIG) fusesoc_opts)
CORE_DEFS     = $(patsubst --%,-DIBEX_CFG_%,$(or $(CORE_FIELDS),$(error \
                  cannot read the configuration '$(CONFIG)' from $(CORE_CONFIGS))))

TB_SRCS := tb/stl_tb.sv tb/main.cpp
ifeq ($(NETLIST),)
CORE_DEPS := rtl.f tb/stl_core.sv $(CORE_CONFIGS)
CORE_ARGS  = $(CORE_DEFS) -f rtl.f $(VLT) $(abspath tb/stl_core.sv)
else
CORE_DEPS := $(NETLIST) $(CELLS)
CORE_ARGS := $(VLT) $(CORE_DEPS)
endif

.PHONY: sim
sim: $(SIM_BIN)

$(SIM_BIN): $(CORE_DEPS) $(TB_SRCS) sw/common/stl_regs.h $(VLT)
	@mkdir -p $(SIM_DIR)
	$(VERILATOR) $(VFLAGS) -Mdir $(SIM_DIR) $(CORE_ARGS) $(abspath $(TB_SRCS))
	@# The precompiled headers are nearly all of what a build leaves behind,
	@# about 170 MB, and a campaign has a simulator per chunk.
	@rm -f $(SIM_DIR)/*.gch

# Which tools the flow would use here, and whether they will do.
.PHONY: check-tools
check-tools:
	@$(PYTHON) scripts/check_tools.py --ibex-root $(IBEX_ROOT) --build $(OUT) \
	  --verilator $(VERILATOR) --cross $(CROSS)

# Software: make sw PROG=smoke
PROG ?= smoke
SW_DIR := $(OUT)/sw/$(PROG)
SW_ELF := $(SW_DIR)/$(PROG).elf
SW_SRCS := sw/common/crt0.S $(wildcard sw/$(PROG)/*.c sw/$(PROG)/*.S)

# The self-test library, and the programs that are linked with it. STL_CONFIG
# has what depends on the core's configuration and on the system.
STL_CONFIG ?= stl/config/$(CONFIG)
STL_SRCS   := $(wildcard stl/src/*.S)
STL_INCS    = -Istl/include -I$(if $(wildcard $(STL_CONFIG)/stl_config.h),$(STL_CONFIG),$(error \
                the library has no configuration $(STL_CONFIG)))
STL_USERS  := stl stl_check
ifneq ($(filter $(PROG),$(STL_USERS)),)
SW_SRCS  += $(STL_SRCS)
SW_INCS  := $(STL_INCS)
endif

ARCH   := -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany
CFLAGS := $(ARCH) -O2 -g \
          -ffreestanding -fno-builtin -fno-tree-loop-distribute-patterns \
          -nostdlib -nostartfiles -static -Wall -Wextra \
          -Isw/common $(SW_INCS) $(EXTRA_CFLAGS)

.PRECIOUS: %.bin
.PHONY: sw
sw: $(SW_DIR)/$(PROG).vmem

LINK_LD ?= sw/common/link.ld

$(SW_ELF): $(SW_SRCS) $(LINK_LD) sw/common/stl_tb.h FORCE
	@mkdir -p $(SW_DIR)
	$(CROSS)gcc $(CFLAGS) -T $(LINK_LD) -o $@ $(SW_SRCS)
	$(CROSS)objdump -d $@ > $(SW_DIR)/$(PROG).dis

%.bin: %.elf
	$(CROSS)objcopy -O binary $< $@

%.vmem: %.bin
	$(PYTHON) scripts/bin2vmem.py $< $@

# The library as an archive, with its headers: make lib. It has the signatures
# and the addresses of STL_CONFIG built in. No -g: that would put the paths of
# this machine into it.
LIB_DIR  := $(OUT)/lib
LIB_OBJS := $(patsubst stl/src/%.S,$(OUT)/lib_obj/%.o,$(STL_SRCS))

$(OUT)/lib_obj/%.o: stl/src/%.S FORCE
	@mkdir -p $(@D)
	$(CROSS)gcc $(ARCH) $(STL_INCS) -c -o $@ $<

.PHONY: lib
lib: $(LIB_OBJS)
	@rm -rf $(LIB_DIR)
	@mkdir -p $(LIB_DIR)/include
	$(CROSS)ar rcsD $(LIB_DIR)/libstl.a $(LIB_OBJS)
	cp stl/include/stl.h $(STL_CONFIG)/stl_config.h $(STL_CONFIG)/stl_expected.h $(LIB_DIR)/include

# The self-test library compares each test's signature with the value a
# fault-free core produces. Those values are in stl_expected.h in STL_CONFIG,
# which is kept in the repository, so building the library needs no simulator.
#
#   make expected        write that file again, after a test was changed
#   make check-expected  fail if it is not what `make expected` would write
#   make golden          run the library on the fault-free core; it must pass,
#                        and pass again with the bus answering at other times,
#                        linked in other places, and linked from `make lib`.
#                        Then the same for sw/stl_check, which calls every test
#                        and checks that it left the caller's registers and
#                        memory alone; the testbench's write guard must have
#                        nothing to report.
GOLDEN_SIM   := $(OUT)/sim/golden/Vstl_tb
EXPECTED_DIR := $(OUT)/sw/stl_expected
GEN_EXPECTED  = $(PYTHON) scripts/gen_expected.py --sim $(GOLDEN_SIM) \
                --vmem $(EXPECTED_DIR)/stl.vmem --ids stl/include/stl.h

.PHONY: expected check-expected golden
expected check-expected:
	$(MAKE) sw PROG=stl SW_DIR=$(EXPECTED_DIR) EXTRA_CFLAGS=-DSTL_GENERATE_EXPECTED
	$(GEN_EXPECTED) $(if $(filter check-expected,$@),--check) $(STL_CONFIG)/stl_expected.h

# Seeds for the wait cycles of the testbench's bus (+bus_wait). A signature
# must not depend on how long the bus takes.
BUS_WAIT_SEEDS ?= 1 9 31337

# Nor on where the library is linked. It is linked a second time with a
# script that has its code, its data, .stl_far and the stack in other places,
# and has to pass with the same expected values.
ALTERNATE_LD := sw/stl_check/alternate_layout.ld

golden:
	$(MAKE) sw PROG=stl
	$(GOLDEN_SIM) +vmem=$(OUT)/sw/stl/stl.vmem --quiet | tee $(OUT)/sw/stl/golden.log
	@grep -q 'STL END .*result=PASS' $(OUT)/sw/stl/golden.log
	@for seed in $(BUS_WAIT_SEEDS); do \
	  $(GOLDEN_SIM) +vmem=$(OUT)/sw/stl/stl.vmem +bus_wait=$$seed --quiet \
	    | grep 'STL END' | tee $(OUT)/sw/stl/golden.wait.log; \
	  grep -q 'STL END .*result=PASS' $(OUT)/sw/stl/golden.wait.log || exit 1; \
	done
	$(MAKE) sw PROG=stl SW_DIR=$(OUT)/sw/stl_alternate LINK_LD=$(ALTERNATE_LD)
	$(GOLDEN_SIM) +vmem=$(OUT)/sw/stl_alternate/stl.vmem --quiet \
	  | grep 'STL END' | tee $(OUT)/sw/stl_alternate/golden.log
	@grep -q 'STL END .*result=PASS' $(OUT)/sw/stl_alternate/golden.log
	$(MAKE) lib
	$(MAKE) sw PROG=stl SW_DIR=$(OUT)/sw/stl_lib STL_SRCS=$(LIB_DIR)/libstl.a \
	  STL_INCS=-I$(LIB_DIR)/include
	$(GOLDEN_SIM) +vmem=$(OUT)/sw/stl_lib/stl.vmem --quiet \
	  | grep 'STL END' | tee $(OUT)/sw/stl_lib/golden.log
	@grep -q 'STL END .*result=PASS' $(OUT)/sw/stl_lib/golden.log
	$(MAKE) sw PROG=stl_check
	@for wait in "" $(addprefix +bus_wait=,$(BUS_WAIT_SEEDS)); do \
	  $(GOLDEN_SIM) +vmem=$(OUT)/sw/stl_check/stl_check.vmem $$wait --quiet \
	    | grep 'STL END\|STL GUARD' | tee $(OUT)/sw/stl_check/check.log; \
	  grep -q 'STL END .*result=PASS' $(OUT)/sw/stl_check/check.log || exit 1; \
	  ! grep -q 'STL GUARD' $(OUT)/sw/stl_check/check.log || exit 1; \
	done

# The fault-injection flow; see flow/stlflow.
STLFLOW := PYTHONPATH=flow $(PYTHON) -m stlflow --build-dir $(BUILD) --ibex-root $(IBEX_ROOT) \
           --core-config $(CONFIG)
CAMPAIGN ?= stl

.PHONY: faults waive sims campaign report
faults:
	$(STLFLOW) faults

# Needs Yosys with the slang frontend and yices-sat, which is looked for next to
# Yosys (OSS CAD Suite). Set YOSYS in local.mk if it is not on the PATH.
waive:
	$(STLFLOW) waive

sims:
	$(STLFLOW) build

campaign:
	$(STLFLOW) run $(OUT)/sw/$(CAMPAIGN)/$(CAMPAIGN).vmem --name $(CAMPAIGN) $(RUN_FLAGS)

# One row per fault as well: make report REPORT_FLAGS="--csv faults.csv"
report:
	$(STLFLOW) report --name $(CAMPAIGN) $(REPORT_FLAGS)

# The same campaign on a gate netlist of the core; see doc/gate.md. Everything
# it makes is under $(OUT)/gate. `make gate-netlist` needs Yosys, like waive.
STLGATE := $(STLFLOW) gate

.PHONY: gate-netlist gate-faults gate-sims gate-campaign gate-report fmeda
gate-netlist:
	$(STLGATE) netlist

gate-faults:
	$(STLGATE) faults

gate-sims:
	$(STLGATE) build

gate-campaign:
	$(STLGATE) run $(OUT)/sw/$(CAMPAIGN)/$(CAMPAIGN).vmem --name $(CAMPAIGN) $(RUN_FLAGS)

# One row per instance as well: make gate-report REPORT_FLAGS="--blocks-csv blocks.csv"
gate-report:
	$(STLGATE) report --name $(CAMPAIGN) $(REPORT_FLAGS)

# A workbook to support a failure-mode analysis (doc/fmeda.md), and its measured
# rows as CSV: $(OUT)/gate/fmeda/$(CAMPAIGN)-fmeda.xlsx and .csv. Needs openpyxl.
fmeda:
	$(STLGATE) fmeda --name $(CAMPAIGN)

# Pack a release: make release VERSION=v0.1.0. It packs what is there and runs
# no campaign; CAMPAIGNS is the build directory that has the two of them.
CAMPAIGNS ?= $(BUILD)

.PHONY: release
release: golden check-expected
	$(PYTHON) scripts/release.py $(VERSION) --build $(BUILD) --campaigns $(CAMPAIGNS) \
	  --core-config $(CONFIG) --ibex-root $(IBEX_ROOT) --cross $(CROSS)

.PHONY: FORCE clean
FORCE:

clean:
	rm -rf $(OUT)/sim $(OUT)/sw $(OUT)/lib $(OUT)/lib_obj
