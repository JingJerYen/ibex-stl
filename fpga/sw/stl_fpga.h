// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// What the control block of the FPGA system (rtl/stl_fpga_soc.sv) has beyond
// that of the testbench (sw/common/stl_regs.h).

#ifndef STL_FPGA_H_
#define STL_FPGA_H_

#include "stl_tb.h"

// A write of a seed that is not 0: from then on the memory holds back its
// grants in a part of the cycles, differently for each seed. 0 ends it.
#define STL_REG_BUS_WAIT 0x30
// Read only: the clock cycles from the last write to STL_REG_TEST_ID to the
// last write to STL_REG_TEST_SIG.
#define STL_REG_PART_CYCLES 0x34

#ifndef __ASSEMBLER__
static inline uint32_t stl_reg_read(uint32_t offset) {
  return *(volatile uint32_t *)(STL_CTRL_BASE + offset);
}
#endif

#endif  // STL_FPGA_H_
