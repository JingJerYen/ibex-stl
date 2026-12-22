# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# The software test library on a Digilent Cmod A7; README.md here says what
# this builds and how to use it.
#
#   make sw        the program, as the initial contents of the block RAM
#   make sim       simulate the board with Verilator; the text its UART sends
#                  must be that of expected_uart.txt
#   make package   everything Vivado needs to build the bitstream, for a
#                  machine that has neither this repository nor Ibex
#   make bit       the bitstream, with the open-source flow: Yosys,
#                  nextpnr and Project X-Ray
#   make sim-netlist  simulate the netlist of that flow, like make sim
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

# ----------------------------------------------------------------------
# For Vivado
#
# $(OUT)/package holds all it needs; there: vivado -mode batch -source build.tcl
# ----------------------------------------------------------------------
.PHONY: package
package: $(VMEM) $(SIM) sim
	$(PYTHON) scripts/package.py $(OUT)/package --ibex-root $(IBEX_ROOT) \
	  --deps $(SIM_DIR)/V$(TOP)__ver.d $(patsubst -D%,--define %,$(CORE_DEFS)) \
	  --file $(VMEM) --file expected_uart.txt --file README.md --file README.zh-TW.md

# ----------------------------------------------------------------------
# The bitstream, with the open-source flow
#
# Yosys with the slang frontend, nextpnr with the xilinx architecture, and
# Project X-Ray's tools and database. README.md says where they come from.
# ----------------------------------------------------------------------
YOSYS         ?= yosys
NEXTPNR       ?= nextpnr-himbaechel
FASM2FRAMES   ?= fasm2frames
XC7FRAMES2BIT ?= xc7frames2bit
# CHIPDB: nextpnr's database of the die. PRJXRAY_DB: X-Ray's of the family.
PART          ?= xc7a35tcpg236-1

SYN_DIR := $(OUT)/syn
BIT     := $(OUT)/$(TOP).bit

# Yosys's slang frontend takes a declaration with an initialiser as a one-off
# initial value and rejects one that reads nets; ../faultgrade.toml has the
# same rewrite. The clock gate is lowRISC's for Xilinx parts; a file named
# here goes before one of the same module that rtl.f would find.
$(SYN_DIR)/top.json: $(RTL) $(VMEM) ../rtl.f syn/synth.ys syn/xilinx_stubs.sv
	@mkdir -p $(SYN_DIR)
	sed 's/logic unused_scramble_inputs = /logic unused_scramble_inputs; assign unused_scramble_inputs = /' \
	  $(IBEX_ROOT)/rtl/ibex_top.sv > $(SYN_DIR)/ibex_top.sv
	@{ echo "-f $(abspath ../rtl.f)"; echo "-DSYNTHESIS $(CORE_DEFS)"; \
	   echo "$(abspath syn/xilinx_stubs.sv)"; echo "$(SYN_DIR)/ibex_top.sv"; \
	   echo "$(IBEX_ROOT)/vendor/lowrisc_ip/ip/prim_xilinx/rtl/prim_clock_gating.sv"; \
	   for f in $(abspath $(RTL)); do echo "$$f"; done; } > $(SYN_DIR)/sources.f
	cp $(VMEM) $(SYN_DIR)/
	cd $(SYN_DIR) && $(YOSYS) -q -l yosys.log -s $(abspath syn/synth.ys)
	@sed -n '/cells$$/,$$p' $(SYN_DIR)/stat.txt

$(SYN_DIR)/top.fasm: $(SYN_DIR)/top.json cmod_a7.xdc
	cd $(SYN_DIR) && $(NEXTPNR) --device $(PART) --chipdb $(or $(CHIPDB),$(error \
	  set CHIPDB to nextpnr's database of the die)) --json top.json \
	  -o xdc=$(abspath cmod_a7.xdc) -o fasm=top.fasm -o hold-fix=8 --freq 12 -q -l nextpnr.log
	@grep -E 'Max frequency|hold' $(SYN_DIR)/nextpnr.log | tail -6

# From inside the directory: the name of the frames file is written into the
# bitstream, and the path of this machine should not be.
$(BIT): $(SYN_DIR)/top.fasm
	$(FASM2FRAMES) --part $(PART) --db-root $(or $(PRJXRAY_DB),$(error \
	  set PRJXRAY_DB to Project X-Ray's database of the family)) $< > $(SYN_DIR)/$(TOP).frames
	cd $(SYN_DIR) && $(XC7FRAMES2BIT) --part_file $(PRJXRAY_DB)/$(PART)/part.yaml \
	  --part_name $(PART) --frm_file $(TOP).frames --output_file $@

.PHONY: bit
bit: $(BIT)

# The netlist that Yosys wrote for that flow, simulated like the RTL: the
# same pins, the same text. sim/xilinx_cells.v says what the cells do. A flop
# with a reset has no initial value in the netlist and gets the cell's own.
NET_DIR := $(OUT)/sim_netlist

.PHONY: sim-netlist
sim-netlist: $(SYN_DIR)/top.json
	@mkdir -p $(NET_DIR)
	sed "s/\.INIT(1'hx)/.INIT()/" $(SYN_DIR)/top_syn.v > $(NET_DIR)/top_syn.v
	$(VERILATOR) --cc --exe --build -j 4 -O3 --x-assign 0 --x-initial 0 -Wno-fatal \
	  -CFLAGS -DSTL_FPGA_NETLIST sim/xilinx_cells.v $(NET_DIR)/top_syn.v \
	  $(abspath sim/sim_main.cpp) --top-module $(TOP) --Mdir $(NET_DIR)/obj \
	  > $(NET_DIR)/verilator.log 2>&1 || { tail -30 $(NET_DIR)/verilator.log; exit 1; }
	cd $(NET_DIR) && obj/V$(TOP) uart.txt > sim.log
	diff expected_uart.txt $(NET_DIR)/uart.txt

.PHONY: FORCE
FORCE:
