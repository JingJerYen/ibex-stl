# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# The software test library on a Digilent Cmod A7; README.md here says what
# this builds and how to use it.
#
#   make sw        the program, as the initial contents of the block RAM
#   make sim       simulate the board with Verilator; the text its UART sends
#                  must be that of expected_uart.txt
#
# The paths and tools are those of the Makefile one level up, and local.mk
# there is read here too.

-include ../local.mk

IBEX_ROOT ?= $(abspath ../../ibex)
BUILD     ?= $(abspath ../../ibex-build)
export IBEX_ROOT

CONFIG    ?= small
OUT       := $(BUILD)$(if $(filter-out small,$(CONFIG)),/$(CONFIG))/fpga

VERILATOR ?= verilator
CROSS     ?= riscv64-unknown-elf-
PYTHON    ?= python3

# The RAM has 2**RAM_ADDR_W words: 64 KiB.
RAM_ADDR_W ?= 14

# Every field of the core's configuration, as a macro for tb/stl_core.sv.
CORE_FIELDS = $(shell $(PYTHON) $(IBEX_ROOT)/util/ibex_config.py \
                --config_filename $(IBEX_ROOT)/ibex_configs.yaml $(CONFIG) fusesoc_opts)
CORE_DEFS   = $(patsubst --%,-DIBEX_CFG_%,$(or $(CORE_FIELDS),$(error \
                cannot read the configuration '$(CONFIG)')))

RTL := ../tb/stl_core.sv rtl/stl_fpga_ram.v rtl/stl_fpga_uart_tx.sv rtl/stl_fpga_soc.sv \
       rtl/stl_fpga_cmod_a7.sv
TOP := stl_fpga_cmod_a7

# ----------------------------------------------------------------------
# The program
# ----------------------------------------------------------------------
STL_CONFIG ?= ../stl/config/$(CONFIG)
SW_SRCS    := sw/start.S sw/stl_fpga_main.c $(wildcard ../stl/src/*.S)
SW_ELF     := $(OUT)/sw/stl_fpga.elf
VMEM       := $(OUT)/stl_fpga.vmem

ARCH   := -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany
CFLAGS := $(ARCH) -O2 -g \
          -ffreestanding -fno-builtin -fno-tree-loop-distribute-patterns \
          -nostdlib -nostartfiles -static -Wall -Wextra \
          -Isw -I../sw/common -I../stl/include -I$(STL_CONFIG)

.PHONY: sw
sw: $(VMEM)

# The linker script is the testbench's: the program is laid out as it is there.
$(SW_ELF): $(SW_SRCS) ../sw/common/link.ld FORCE
	@mkdir -p $(@D)
	$(CROSS)gcc $(CFLAGS) -T ../sw/common/link.ld -o $@ $(SW_SRCS)
	$(CROSS)objdump -d $@ > $(basename $@).dis
	@# A reset runs the program again without loading it again.
	@test "$$($(CROSS)size -A $@ | awk '$$1 == ".data" {n = $$2} END {print n + 0}')" = 0 || \
	  { echo "error: the program has initialised data that it could write to"; exit 1; }

$(VMEM): $(SW_ELF)
	$(CROSS)objcopy -O binary $< $(basename $<).bin
	$(PYTHON) scripts/fold_vmem.py --addr-width $(RAM_ADDR_W) $(basename $<).bin $@

# ----------------------------------------------------------------------
# Simulation
# ----------------------------------------------------------------------
SIM_DIR := $(OUT)/sim
SIM     := $(SIM_DIR)/V$(TOP)

$(SIM): $(RTL) sim/sim_main.cpp ../rtl.f
	@mkdir -p $(OUT)
	$(VERILATOR) --cc --exe --build -j 4 -O3 --x-assign 0 --x-initial 0 --no-assert -Wno-fatal \
	  $(CORE_DEFS) -f ../rtl.f $(RTL) $(abspath sim/sim_main.cpp) \
	  --top-module $(TOP) -GRamAddrW=$(RAM_ADDR_W) -GResetW=6 --Mdir $(SIM_DIR) \
	  > $(OUT)/verilator.log 2>&1 || { tail -30 $(OUT)/verilator.log; exit 1; }

.PHONY: sim
sim: $(VMEM) $(SIM)
	cd $(OUT) && $(SIM) uart.txt > sim.log
	diff expected_uart.txt $(OUT)/uart.txt

# After a change to the library or to the program: look at the new text, then
# make it the expected one.
.PHONY: expected-uart
expected-uart: $(VMEM) $(SIM)
	cd $(OUT) && $(SIM) uart.txt > sim.log
	cp $(OUT)/uart.txt expected_uart.txt

.PHONY: FORCE
FORCE:
