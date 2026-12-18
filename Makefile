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
export CONFIG
OUT    := $(BUILD)$(if $(filter-out small,$(CONFIG)),/$(CONFIG))

VERILATOR ?= verilator
CROSS     ?= riscv64-unknown-elf-
PYTHON    ?= python3
export VERILATOR
ifdef YOSYS
export YOSYS
endif
ifdef SAT_SOLVER
export SAT_SOLVER
endif

# The tool that runs the fault campaigns, a repository of its own. It is a
# submodule here; FAULTGRADE=<directory> takes another checkout.
FAULTGRADE ?= faultgrade
FG_PATH     = $(if $(wildcard $(FAULTGRADE)/faultgrade/__main__.py),$(FAULTGRADE),$(error \
                there is no faultgrade in '$(FAULTGRADE)'; run: git submodule update --init))

# Every field of the configuration, as a macro for tb/stl_core.sv.
CORE_CONFIGS := $(IBEX_ROOT)/ibex_configs.yaml
CORE_FIELDS   = $(shell $(PYTHON) $(IBEX_ROOT)/util/ibex_config.py \
                  --config_filename $(CORE_CONFIGS) $(CONFIG) fusesoc_opts)
CORE_DEFS     = $(patsubst --%,-D IBEX_CFG_%,$(or $(CORE_FIELDS),$(error \
                  cannot read the configuration '$(CONFIG)' from $(CORE_CONFIGS))))

# FG is for the steps that read the sources of the core, FG_RESULTS for those
# that do not.
FG_RESULTS = PYTHONPATH=$(FG_PATH) $(PYTHON) -m faultgrade --build-dir $(OUT)
FG         = $(FG_RESULTS) $(CORE_DEFS)

# The simulator without a fault: $(GOLDEN_SIM) +program=<.vmem file>
GOLDEN_SIM := $(OUT)/sim/golden/Vfaultgrade

.PHONY: sim
sim:
	$(FG) rtl build --golden

# Which tools the flow would use here, and whether they will do.
.PHONY: check-tools
check-tools:
	@PYTHONPATH=$(FG_PATH) $(PYTHON) scripts/check_tools.py --ibex-root $(IBEX_ROOT) \
	  --build $(OUT) --cross $(CROSS)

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
	$(GOLDEN_SIM) +program=$(OUT)/sw/stl/stl.vmem --quiet | tee $(OUT)/sw/stl/golden.log
	@grep -q 'FG END .*result=PASS' $(OUT)/sw/stl/golden.log
	@for seed in $(BUS_WAIT_SEEDS); do \
	  $(GOLDEN_SIM) +program=$(OUT)/sw/stl/stl.vmem +bus_wait=$$seed --quiet \
	    | grep 'FG END' | tee $(OUT)/sw/stl/golden.wait.log; \
	  grep -q 'FG END .*result=PASS' $(OUT)/sw/stl/golden.wait.log || exit 1; \
	done
	$(MAKE) sw PROG=stl SW_DIR=$(OUT)/sw/stl_alternate LINK_LD=$(ALTERNATE_LD)
	$(GOLDEN_SIM) +program=$(OUT)/sw/stl_alternate/stl.vmem --quiet \
	  | grep 'FG END' | tee $(OUT)/sw/stl_alternate/golden.log
	@grep -q 'FG END .*result=PASS' $(OUT)/sw/stl_alternate/golden.log
	$(MAKE) lib
	$(MAKE) sw PROG=stl SW_DIR=$(OUT)/sw/stl_lib STL_SRCS=$(LIB_DIR)/libstl.a \
	  STL_INCS=-I$(LIB_DIR)/include
	$(GOLDEN_SIM) +program=$(OUT)/sw/stl_lib/stl.vmem --quiet \
	  | grep 'FG END' | tee $(OUT)/sw/stl_lib/golden.log
	@grep -q 'FG END .*result=PASS' $(OUT)/sw/stl_lib/golden.log
	$(MAKE) sw PROG=stl_check
	@for wait in "" $(addprefix +bus_wait=,$(BUS_WAIT_SEEDS)); do \
	  $(GOLDEN_SIM) +program=$(OUT)/sw/stl_check/stl_check.vmem $$wait --quiet \
	    | grep 'FG END\|STL GUARD' | tee $(OUT)/sw/stl_check/check.log; \
	  grep -q 'FG END .*result=PASS' $(OUT)/sw/stl_check/check.log || exit 1; \
	  ! grep -q 'STL GUARD' $(OUT)/sw/stl_check/check.log || exit 1; \
	done

# The fault-injection flow; see doc/flow.md. `make sims BUILD_FLAGS="-j 12"`
# builds 12 simulators at once, `make campaign RUN_FLAGS="-j 48"` runs 48. With
# "--group c36" in both, a campaign is a quick look at one of them.
CAMPAIGN ?= stl

.PHONY: faults waive sims campaign report
faults:
	$(FG) rtl faults

# Needs Yosys with the slang frontend and yices-sat, which is looked for next to
# Yosys (OSS CAD Suite). Set YOSYS in local.mk if it is not on the PATH.
waive:
	$(FG) rtl waive

sims:
	$(FG) rtl build $(BUILD_FLAGS)

campaign:
	$(FG) rtl campaign $(OUT)/sw/$(CAMPAIGN)/$(CAMPAIGN).vmem --name $(CAMPAIGN) $(RUN_FLAGS)

# One row per fault as well: make report REPORT_FLAGS="--csv faults.csv"
report:
	$(FG_RESULTS) rtl report --name $(CAMPAIGN) $(REPORT_FLAGS)

# The same campaign on a gate netlist of the core; see doc/gate.md. Everything
# it makes is under $(OUT)/gate. `make gate-netlist` needs Yosys, like waive.
.PHONY: gate-netlist gate-faults gate-sims gate-campaign gate-report fmeda
gate-netlist:
	$(FG) gate netlist

gate-faults:
	$(FG) gate faults

gate-sims:
	$(FG) gate build $(BUILD_FLAGS)

gate-campaign:
	$(FG) gate campaign $(OUT)/sw/$(CAMPAIGN)/$(CAMPAIGN).vmem --name $(CAMPAIGN) $(RUN_FLAGS)

# One row per instance as well: make gate-report REPORT_FLAGS="--blocks-csv blocks.csv"
gate-report:
	$(FG_RESULTS) gate report --name $(CAMPAIGN) $(REPORT_FLAGS)

# A workbook to support a failure-mode analysis (faultgrade/doc/fmeda.md), and its measured
# rows as CSV: $(OUT)/gate/fmeda/$(CAMPAIGN)-fmeda.xlsx and .csv. Needs openpyxl.
fmeda:
	$(FG_RESULTS) gate fmeda --name $(CAMPAIGN)

# Pack a release: make release VERSION=v0.1.0. It packs what is there and runs
# no campaign; CAMPAIGNS is the build directory that has the two of them.
CAMPAIGNS ?= $(BUILD)

.PHONY: release
release: golden check-expected
	$(PYTHON) scripts/release.py $(VERSION) --build $(BUILD) --campaigns $(CAMPAIGNS) \
	  --core-config $(CONFIG) --ibex-root $(IBEX_ROOT) --cross $(CROSS) \
	  --faultgrade $(FG_PATH)

.PHONY: FORCE clean
FORCE:

clean:
	rm -rf $(OUT)/sim $(OUT)/sw $(OUT)/lib $(OUT)/lib_obj
