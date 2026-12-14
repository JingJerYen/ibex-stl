# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Where the Ibex sources are, and where everything that gets built goes.
IBEX_ROOT ?= $(abspath ../ibex)
BUILD     ?= $(abspath ../ibex-build)
export IBEX_ROOT

VERILATOR ?= verilator
CROSS     ?= riscv64-unknown-elf-
PYTHON    ?= python3
ifdef YOSYS
export YOSYS
endif

# One simulator per SIM name. A simulator built with VLT=<file> has the
# signals that file marks `forceable`; without it nothing can be injected.
SIM ?= golden
VLT ?=

SIM_DIR := $(BUILD)/sim/$(SIM)
SIM_BIN := $(SIM_DIR)/Vstl_tb

# Parallel compile jobs for one simulator; 0 lets Verilator use every core.
VJOBS ?= 0

# --no-assert: a fault drives the design into states its assertions and
# `unique case` checks rule out, and those would stop the simulation.
VFLAGS := --cc --exe --build -j $(VJOBS) --vpi --top-module stl_tb \
          -O3 --x-assign 0 --x-initial 0 --no-assert -Wno-fatal \
          -CFLAGS "-O2 -std=c++17 -I$(abspath sw/common)"

TB_SRCS := tb/stl_core.sv tb/stl_tb.sv tb/main.cpp

.PHONY: sim
sim: $(SIM_BIN)

$(SIM_BIN): rtl.f $(TB_SRCS) sw/common/stl_regs.h $(VLT)
	@mkdir -p $(SIM_DIR)
	$(VERILATOR) $(VFLAGS) -Mdir $(SIM_DIR) -f rtl.f $(VLT) $(abspath $(TB_SRCS))

# Software: make sw PROG=smoke
PROG ?= smoke
SW_DIR := $(BUILD)/sw/$(PROG)
SW_ELF := $(SW_DIR)/$(PROG).elf
SW_SRCS := sw/common/crt0.S $(wildcard sw/$(PROG)/*.c sw/$(PROG)/*.S)

# Programs that link the self-test library without being it: they get its
# tests, and not the program that runs them on the testbench.
STL_USERS := stl_check
ifneq ($(filter $(PROG),$(STL_USERS)),)
SW_SRCS += $(filter-out sw/stl/stl_main.c,$(wildcard sw/stl/*.c sw/stl/*.S))
EXTRA_CFLAGS += -Isw/stl
endif

CFLAGS := -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany -O2 -g \
          -ffreestanding -fno-builtin -fno-tree-loop-distribute-patterns \
          -nostdlib -nostartfiles -static -Wall -Wextra \
          -Isw/common -Isw/$(PROG) -I$(SW_DIR) $(EXTRA_CFLAGS)

.PRECIOUS: %.bin
.PHONY: sw
sw: $(SW_DIR)/$(PROG).vmem

$(SW_ELF): $(SW_SRCS) sw/common/link.ld sw/common/stl_tb.h FORCE
	@mkdir -p $(SW_DIR)
	$(CROSS)gcc $(CFLAGS) -T sw/common/link.ld -o $@ $(SW_SRCS)
	$(CROSS)objdump -d $@ > $(SW_DIR)/$(PROG).dis

%.bin: %.elf
	$(CROSS)objcopy -O binary $< $@

%.vmem: %.bin
	$(PYTHON) scripts/bin2vmem.py $< $@

# The self-test library compares each test's signature with the value a
# fault-free core produces. Those values are in sw/stl/stl_expected.h, which
# is kept in the repository, so building the library needs no simulator.
#
#   make expected        write that file again, after a test was changed
#   make check-expected  fail if it is not what `make expected` would write
#   make golden          run the library on the fault-free core; it must pass,
#                        and pass again with the bus answering at other times.
#                        Then the same for sw/stl_check, which calls every test
#                        and checks that it left the caller's registers and
#                        memory alone; the testbench's write guard must have
#                        nothing to report.
GOLDEN_SIM   := $(BUILD)/sim/golden/Vstl_tb
EXPECTED_DIR := $(BUILD)/sw/stl_expected
GEN_EXPECTED  = $(PYTHON) scripts/gen_expected.py --sim $(GOLDEN_SIM) \
                --vmem $(EXPECTED_DIR)/stl.vmem --ids sw/stl/stl.h

.PHONY: expected check-expected golden
expected check-expected:
	$(MAKE) sw PROG=stl SW_DIR=$(EXPECTED_DIR) EXTRA_CFLAGS=-DSTL_GENERATE_EXPECTED
	$(GEN_EXPECTED) $(if $(filter check-expected,$@),--check) sw/stl/stl_expected.h

# Seeds for the wait cycles of the testbench's bus (+bus_wait). A signature
# must not depend on how long the bus takes.
BUS_WAIT_SEEDS ?= 1 9 31337

golden:
	$(MAKE) sw PROG=stl
	$(GOLDEN_SIM) +vmem=$(BUILD)/sw/stl/stl.vmem --quiet | tee $(BUILD)/sw/stl/golden.log
	@grep -q 'STL END .*result=PASS' $(BUILD)/sw/stl/golden.log
	@for seed in $(BUS_WAIT_SEEDS); do \
	  $(GOLDEN_SIM) +vmem=$(BUILD)/sw/stl/stl.vmem +bus_wait=$$seed --quiet \
	    | grep 'STL END' | tee $(BUILD)/sw/stl/golden.wait.log; \
	  grep -q 'STL END .*result=PASS' $(BUILD)/sw/stl/golden.wait.log || exit 1; \
	done
	$(MAKE) sw PROG=stl_check
	@for wait in "" $(addprefix +bus_wait=,$(BUS_WAIT_SEEDS)); do \
	  $(GOLDEN_SIM) +vmem=$(BUILD)/sw/stl_check/stl_check.vmem $$wait --quiet \
	    | grep 'STL END\|STL GUARD' | tee $(BUILD)/sw/stl_check/check.log; \
	  grep -q 'STL END .*result=PASS' $(BUILD)/sw/stl_check/check.log || exit 1; \
	  ! grep -q 'STL GUARD' $(BUILD)/sw/stl_check/check.log || exit 1; \
	done

# The fault-injection flow; see flow/stlflow.
STLFLOW := PYTHONPATH=flow $(PYTHON) -m stlflow --build-dir $(BUILD) --ibex-root $(IBEX_ROOT)
CAMPAIGN ?= stl

.PHONY: faults waive sims campaign report
faults:
	$(STLFLOW) faults

# Needs Yosys with the slang frontend (OSS CAD Suite): make waive YOSYS=<path>
waive:
	$(STLFLOW) waive

sims:
	$(STLFLOW) build

campaign:
	$(STLFLOW) run $(BUILD)/sw/$(CAMPAIGN)/$(CAMPAIGN).vmem --name $(CAMPAIGN) $(RUN_FLAGS)

# One row per fault as well: make report REPORT_FLAGS="--csv faults.csv"
report:
	$(STLFLOW) report --name $(CAMPAIGN) $(REPORT_FLAGS)

.PHONY: FORCE clean
FORCE:

clean:
	rm -rf $(BUILD)/sim $(BUILD)/sw
