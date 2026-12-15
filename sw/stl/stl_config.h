// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// What the library has to be told about the system it runs in.
//
// Most tests need nothing from outside the core. The two below do: a bus
// error and an interrupt come from the system. The values here are those of
// the testbench in this repository. In another system, change them, or leave
// a group out: the part of the test that needs it is then not built. Either
// way the signatures change, and stl_expected.h has to be generated again.

#ifndef STL_CONFIG_H_
#define STL_CONFIG_H_

#include "stl_regs.h"

// Two addresses at which a load, a store and an instruction fetch are each
// answered with a bus error, and where a store does no harm. Between them
// they should have every address bit at 0 and at 1. Used by stl_trap, which
// also reads the word behind each: a load that starts in the word before
// goes on into it. Whether that word answers with an error does not matter.
#define STL_CFG_BUS_ERROR_ADDR_0 0x55555554
#define STL_CFG_BUS_ERROR_ADDR_1 0xaaaaaaa8

// How stl_irq raises an interrupt: by writing to a register.
//
//   STL_CFG_IRQ_REG        A set bit n raises the interrupt that has bit n in
//                          mip and mie, for as long as the bit stays set.
//                          Bit 31 is the non-maskable interrupt.
//   STL_CFG_IRQ_LATER_REG  The same, but the interrupt is raised some tens of
//                          cycles after the write: long enough to execute a
//                          wfi first.
//   STL_CFG_IRQ_MASK       The interrupts that can be raised this way.
//   STL_CFG_IRQ_NMI        Defined if bit 31 can be.
#define STL_CFG_IRQ_REG (STL_CTRL_BASE + STL_REG_IRQ)
#define STL_CFG_IRQ_LATER_REG (STL_CTRL_BASE + STL_REG_IRQ_LATER)
#define STL_CFG_IRQ_MASK 0x7fff0888
#define STL_CFG_IRQ_NMI

#endif  // STL_CONFIG_H_
