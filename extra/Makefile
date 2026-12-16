# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Unit test of stl_monitor.sv, on its own: make -C extra

ROOT      := $(abspath ..)
-include $(ROOT)/local.mk
BUILD     ?= $(abspath $(ROOT)/../ibex-build)
VERILATOR ?= verilator

OUT := $(BUILD)/monitor_test

.PHONY: test
test:
	@mkdir -p $(OUT)
	$(VERILATOR) --binary --timing -Wall --top-module stl_monitor_tb -Mdir $(OUT) \
	    $(ROOT)/extra/stl_monitor.sv $(ROOT)/extra/stl_monitor_tb.sv
	$(OUT)/Vstl_monitor_tb
