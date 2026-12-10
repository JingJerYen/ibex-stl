// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The testbench's control block, as seen from the program.

#ifndef STL_TB_H_
#define STL_TB_H_

#define STL_CTRL_BASE 0x00020000

#define STL_REG_CHAR_OUT 0x00   // low byte is printed
#define STL_REG_SIM_CTRL 0x08   // bit 0: stop the simulation
#define STL_REG_SIGNATURE 0x10  // the program's result word
#define STL_REG_STATUS 0x14     // one of the values below
#define STL_REG_TEST_ID 0x18    // the test the next signature belongs to
#define STL_REG_TEST_SIG 0x1c   // signature of that test; logged by the testbench

#define STL_STATUS_INJECT_START 1  // the fault may be injected from here on
#define STL_STATUS_PASS 2          // self-check passed; ends the run
#define STL_STATUS_FAIL 3          // self-check found a mismatch; ends the run
#define STL_STATUS_TRAP 4          // unexpected trap, signature = mcause; ends the run

#ifndef __ASSEMBLER__
#include <stdint.h>

static inline void stl_reg_write(uint32_t offset, uint32_t value) {
  *(volatile uint32_t *)(STL_CTRL_BASE + offset) = value;
}

static inline void stl_putc(char c) { stl_reg_write(STL_REG_CHAR_OUT, (uint8_t)c); }

static inline void stl_puts(const char *s) {
  while (*s) stl_putc(*s++);
}
#endif

#endif  // STL_TB_H_
