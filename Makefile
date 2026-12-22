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
# The RISC-V compiler, where it is not the GCC of CROSS. For clang and LLVM:
#   make golden CROSS=llvm- RISCV_CC="clang --target=riscv32-unknown-elf -fuse-ld=lld"
RISCV_CC  ?= $(CROSS)gcc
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

# faultgrade, with what faultgrade.toml cannot know: the configuration of the
# core as macros, and the build directory. The program of the campaigns is the
# library's test program; faultgrade.toml lists it as ${STL_PROGRAM}, and as
# ${STL_TESTS} the file that has the names of its tests, for the reports.
FG          = PYTHONPATH=$(FG_PATH) $(PYTHON) -m faultgrade --build-dir $(OUT) $(CORE_DEFS)
STL_PROGRAM := $(OUT)/sw/stl/stl.vmem
export STL_PROGRAM
STL_TESTS   := $(OUT)/sw/stl/tests.csv
export STL_TESTS

# The simulator without a fault: $(GOLDEN_SIM) +program=<.vmem file>. golden
# and expected build it first; faultgrade builds it again only if it is not
# current.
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

# The software test library, and the programs that are linked with it.
# STL_CONFIG has what depends on the core's configuration and on the system.
STL_CONFIG ?= stl/config/$(CONFIG)
STL_SRCS   := $(wildcard stl/src/*.S)
STL_INCS    = -Istl/include -I$(if $(wildcard $(STL_CONFIG)/stl_config.h),$(STL_CONFIG),$(error \
                the library has no configuration $(STL_CONFIG)))
STL_USERS  := stl stl_check stl_interrupts
ifneq ($(filter $(PROG),$(STL_USERS)),)
SW_SRCS  += $(STL_SRCS)
SW_INCS  := $(STL_INCS)
endif

ARCH   := -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany
# So that GCC makes no calls of memset and memcpy, which are not there. clang
# does not know the option, and needs none besides -fno-builtin.
CC_IS_CLANG := $(findstring clang,$(RISCV_CC))
CFLAGS := $(ARCH) -O2 -g \
          -ffreestanding -fno-builtin \
          $(if $(CC_IS_CLANG),,-fno-tree-loop-distribute-patterns) \
          -nostdlib -nostartfiles -static -Wall -Wextra \
          -Isw/common $(SW_INCS) $(EXTRA_CFLAGS)

.PRECIOUS: %.bin
.PHONY: sw
sw: $(SW_DIR)/$(PROG).vmem

LINK_LD ?= sw/common/link.ld

$(SW_ELF): $(SW_SRCS) $(LINK_LD) sw/common/stl_tb.h FORCE
	@mkdir -p $(SW_DIR)
	$(RISCV_CC) $(CFLAGS) -T $(LINK_LD) -o $@ $(SW_SRCS)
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
	$(RISCV_CC) $(ARCH) $(STL_INCS) -c -o $@ $<

.PHONY: lib
lib: $(LIB_OBJS)
	@rm -rf $(LIB_DIR)
	@mkdir -p $(LIB_DIR)/include
	$(CROSS)ar rcsD $(LIB_DIR)/libstl.a $(LIB_OBJS)
	cp stl/include/stl.h $(STL_CONFIG)/stl_config.h $(STL_CONFIG)/stl_expected.h $(LIB_DIR)/include

# The library compares each test's signature with the value a fault-free core
# produces. Those values are in stl_expected.h in STL_CONFIG, which is kept in
# the repository, so building the library needs no simulator.
#
#   make expected        write that file again, after a test was changed
#   make check-expected  fail if it is not what `make expected` would write
#   make golden          run the library on the fault-free core; it must pass,
#                        and pass again with the bus answering at other times,
#                        linked in other places, and linked from `make lib`.
#                        No part may take longer than MAX_PART_CYCLES.
#                        Then sw/stl_check, which calls every part and checks
#                        that it left the caller's registers and memory alone;
#                        the testbench's write guard must have nothing to
#                        report. And sw/stl_interrupts, which has an interrupt
#                        come during every part and taken after it.
#   make cycles          how many cycles each part takes
#   make monitor-ids     the parts, as parameters of extra/stl_monitor.sv
EXPECTED_DIR := $(OUT)/sw/stl_expected
GEN_EXPECTED  = $(PYTHON) scripts/gen_expected.py --sim $(GOLDEN_SIM) \
                --vmem $(EXPECTED_DIR)/stl.vmem --ids stl/include/stl.h

# An application holds its interrupts off for as long as a part runs. This is
# without wait cycles of the bus, wherever the library is linked.
MAX_PART_CYCLES ?= 5000
PART_CYCLES      = $(PYTHON) scripts/part_cycles.py --ids stl/include/stl.h

.PHONY: expected check-expected golden cycles monitor-ids
expected check-expected: sim
	$(MAKE) sw PROG=stl SW_DIR=$(EXPECTED_DIR) EXTRA_CFLAGS=-DSTL_GENERATE_EXPECTED
	$(GEN_EXPECTED) $(if $(filter check-expected,$@),--check) $(STL_CONFIG)/stl_expected.h

$(STL_TESTS): FORCE
	@mkdir -p $(@D)
	@$(PYTHON) scripts/test_names.py --cc '$(RISCV_CC)' $(STL_INCS) $@

# Seeds for the wait cycles of the testbench's bus (+bus_wait). A signature
# must not depend on how long the bus takes.
BUS_WAIT_SEEDS ?= 1 9 31337

# Nor on where the library is linked. It is linked a second time with a
# script that has its code, its data, .stl_far and the stack in other places,
# and has to pass with the same expected values.
ALTERNATE_LD := sw/stl_check/alternate_layout.ld

golden: sim
	$(MAKE) sw PROG=stl
	$(GOLDEN_SIM) +program=$(STL_PROGRAM) --quiet | tee $(OUT)/sw/stl/golden.log
	@grep -q 'FG END .*result=PASS' $(OUT)/sw/stl/golden.log
	@$(PART_CYCLES) --max $(MAX_PART_CYCLES) $(OUT)/sw/stl/golden.log
	@for seed in $(BUS_WAIT_SEEDS); do \
	  $(GOLDEN_SIM) +program=$(STL_PROGRAM) +bus_wait=$$seed --quiet \
	    | grep 'FG END' | tee $(OUT)/sw/stl/golden.wait.log; \
	  grep -q 'FG END .*result=PASS' $(OUT)/sw/stl/golden.wait.log || exit 1; \
	done
	$(MAKE) sw PROG=stl SW_DIR=$(OUT)/sw/stl_alternate LINK_LD=$(ALTERNATE_LD)
	$(GOLDEN_SIM) +program=$(OUT)/sw/stl_alternate/stl.vmem --quiet \
	  > $(OUT)/sw/stl_alternate/golden.log
	@grep 'FG END' $(OUT)/sw/stl_alternate/golden.log
	@grep -q 'FG END .*result=PASS' $(OUT)/sw/stl_alternate/golden.log
	@$(PART_CYCLES) --max $(MAX_PART_CYCLES) $(OUT)/sw/stl_alternate/golden.log
	$(MAKE) lib
	$(MAKE) sw PROG=stl SW_DIR=$(OUT)/sw/stl_lib STL_SRCS=$(LIB_DIR)/libstl.a \
	  STL_INCS=-I$(LIB_DIR)/include
	$(GOLDEN_SIM) +program=$(OUT)/sw/stl_lib/stl.vmem --quiet \
	  | grep 'FG END' | tee $(OUT)/sw/stl_lib/golden.log
	@grep -q 'FG END .*result=PASS' $(OUT)/sw/stl_lib/golden.log
	$(MAKE) sw PROG=stl_check
	$(MAKE) sw PROG=stl_interrupts
	@for prog in stl_check stl_interrupts; do \
	  for wait in "" $(addprefix +bus_wait=,$(BUS_WAIT_SEEDS)); do \
	    $(GOLDEN_SIM) +program=$(OUT)/sw/$$prog/$$prog.vmem $$wait --quiet \
	      | grep 'FG END\|STL GUARD' | tee $(OUT)/sw/$$prog/check.log; \
	    grep -q 'FG END .*result=PASS' $(OUT)/sw/$$prog/check.log || exit 1; \
	    ! grep -q 'STL GUARD' $(OUT)/sw/$$prog/check.log || exit 1; \
	  done; \
	done

cycles monitor-ids: sim
	$(MAKE) sw PROG=stl
	@$(GOLDEN_SIM) +program=$(STL_PROGRAM) --quiet > $(OUT)/sw/stl/cycles.log
	@$(PART_CYCLES) $(if $(filter cycles,$@),--list,--monitor) $(OUT)/sw/stl/cycles.log

# The fault campaigns; see doc/flow.md and doc/gate.md. faultgrade does each
# step only if its result is not current, and writes faultgrade.log in $(OUT).
#
#   make rtl              every step of the RTL flow, and the coverage
#   make gate             every step of the gate-level flow, and the FMEDA workbook
#   make report           the full report of the RTL campaign
#   make fg CMD="..."     any other faultgrade command, such as
#                         make fg CMD="gate report"
#                         make fg CMD="rtl campaign --group c36 --limit 100"
#                         make fg CMD=status
#
# FLAGS go to rtl, gate and report: make rtl FLAGS="-j 48". The waive analysis
# of rtl and the whole of gate need Yosys; see local.mk.example.
.PHONY: rtl gate report fg
# gate compares the netlist with the RTL on the program, with the RTL's
# fault-free simulator.
gate: sim
rtl gate report fg: $(STL_TESTS)
rtl gate:
	$(MAKE) sw PROG=stl
	$(FG) $@ $(FLAGS)

report:
	$(FG) rtl report $(FLAGS)

fg:
	$(FG) $(CMD)

# Pack a release: make release VERSION=v0.1.0. It packs what is there and runs
# no campaign; CAMPAIGNS is the build directory that has the two of them.
CAMPAIGNS ?= $(BUILD)

.PHONY: release
release: golden check-expected $(STL_TESTS)
	$(PYTHON) scripts/release.py $(VERSION) --build $(BUILD) --campaigns $(CAMPAIGNS) \
	  --core-config $(CONFIG) --ibex-root $(IBEX_ROOT) --cross $(CROSS) \
	  --faultgrade $(FG_PATH)

.PHONY: FORCE clean
FORCE:

clean:
	rm -rf $(OUT)/sim $(OUT)/sw $(OUT)/lib $(OUT)/lib_obj
