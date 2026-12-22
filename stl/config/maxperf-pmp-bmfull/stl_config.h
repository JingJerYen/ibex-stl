// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// What the library has to be told about the system it runs in, and about the
// core.
//
// Most tests need nothing from outside the core. The two below do: a bus
// error and an interrupt come from the system. The values here are those of
// the testbench in this repository. In another system, change them, or leave
// a group out, and its line in the list of parts at the end: the part of the
// test that needs it is then not built. After a change stl_expected.h has to
// be generated again.

#ifndef STL_CONFIG_H_
#define STL_CONFIG_H_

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
#define STL_CFG_IRQ_REG 0x00020020
#define STL_CFG_IRQ_LATER_REG 0x00020024
#define STL_CFG_IRQ_MASK 0x7fff0888
#define STL_CFG_IRQ_NMI

// What the core has beyond RV32IMC, one line for each of these:
//
//   STL_CFG_ZCB            the extension Zcb
//   STL_CFG_ZCMP           the extension Zcmp
//   STL_CFG_PMP            physical memory protection, with 16 entries
//   STL_CFG_BITMANIP       bit manipulation, RV32BBalanced: Zba, Zbb, Zbs
//   STL_CFG_BITMANIP_FULL  besides the one before, for RV32BFull: Zbc, Zbkb, Zbkx
//
// The tests that expect a trap where the core has nothing depend on it.
// stl_zc, which tests the first two, is built if one of them is defined,
// stl_pmp if the core has a PMP, and stl_bitmanip if it has bit manipulation.
#define STL_CFG_ZCB
#define STL_CFG_ZCMP
#define STL_CFG_PMP
#define STL_CFG_BITMANIP
#define STL_CFG_BITMANIP_FULL

// The parts of the library that are built with this file, in the order a
// caller that goes through the list runs them: X(TEST, test, n) for each, see
// stl.h. If something above comes or goes, so does its line here.
#define STL_PARTS(X)     \
  STL_PARTS_REGFILE(X)   \
  STL_PARTS_ALU(X)       \
  STL_PARTS_MULDIV(X)    \
  STL_PARTS_CSR(X)       \
  STL_PARTS_TRAP(X)      \
  STL_PARTS_TRAP_BUS(X)  \
  STL_PARTS_IRQ(X)       \
  STL_PARTS_LOADSTORE(X) \
  STL_PARTS_BRANCH(X)    \
  STL_PARTS_DECODE(X)    \
  STL_PARTS_ZCB(X)       \
  STL_PARTS_ZCMP(X)      \
  STL_PARTS_PMP(X)       \
  STL_PARTS_BITMANIP(X)

#endif  // STL_CONFIG_H_
