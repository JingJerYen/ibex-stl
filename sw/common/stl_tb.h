// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The testbench's control block, as seen from the program.

#ifndef STL_TB_H_
#define STL_TB_H_

#include "stl_regs.h"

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
