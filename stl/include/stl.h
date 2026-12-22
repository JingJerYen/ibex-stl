// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Self-test library for the Ibex core: the interface.
//
// A test comes in parts, and every part is a function of its own: part 3 of
// the ALU test is stl_alu_3(). It takes no arguments and returns STL_PASS, or
// anything else if the core did not behave as a fault-free one. No part
// depends on another one: call any of them, in any order, whenever there is
// time for it. No part takes more than 5000 cycles on the testbench, where
// the memory never makes the core wait.
//
// How a part decides
//   It folds every result it produces into a 32-bit signature and returns
//   that signature XORed with the value a fault-free core produces
//   (stl_expected.h). The result is 0 when the two agree, and what differs
//   between them otherwise; no comparison is made on the way.
//
// What the caller has to provide
//   - Machine mode, with interrupts off while a part runs, and not from a
//     trap handler. Some parts use every register, the stack pointer
//     included; some change control and status registers and put them back.
//     stl_run() turns interrupts off for the one part it runs. Between two
//     parts they may be on.
//   - A watchdog and a handler for unexpected traps. A fault can make a test
//     hang or trap instead of returning.
//   - A check of the flow counter, below. stl_run() does it.
//   - For the trap and the interrupt test, what stl_config.h asks for. These
//     two, the decoder test and the PMP test take traps of their own through
//     a vector of their own.
//   - For the PMP test, a PMP in which nothing is locked for good: see
//     stl_pmp.S.
//   - A place for two sections. .stl_data is all the memory the tests write
//     to; they do not use the stack. It goes into RAM and needs no initial
//     value.
//     .stl_far is a little code and a few constants, loaded with the rest
//     of the program, that should be as far from the rest of the library as
//     the memory allows.
//
// The tests are written in assembly throughout, so that the instructions
// executed, and with them the signature and the fault coverage, do not depend
// on a compiler.

#ifndef STL_H_
#define STL_H_

#define STL_PASS 0

// One number per test, and from it one per part: STL_PART(ALU, 3).
#define STL_ID_REGFILE 1
#define STL_ID_ALU 2
#define STL_ID_MULDIV 3
#define STL_ID_CSR 4
#define STL_ID_TRAP 5
#define STL_ID_IRQ 6
#define STL_ID_LOADSTORE 7
#define STL_ID_BRANCH 8
#define STL_ID_DECODE 9
#define STL_ID_ZC 10
#define STL_ID_PMP 11
#define STL_ID_BITMANIP 12

#define STL_PART(TEST, n) (STL_ID_##TEST*256+(n))

// The parts of every test
//
// X(TEST, test, n) stands for the function stl_<test>_<n>, whose number is
// STL_PART(TEST, n). stl_config.h puts together the list of all parts that a
// configuration of the core has, STL_PARTS(X). A caller that goes through
// that list needs to name no part itself; sw/stl/stl_main.c is an example.

// Register file: every bit, the write decoder, both read ports.
#define STL_PARTS_REGFILE(X) X(REGFILE, regfile, 0)

// ALU: arithmetic, logic, shifts, comparisons, branches. Part 13: the forms with
// a constant, and the 16-bit ones.
#define STL_PARTS_ALU(X)                                         \
  X(ALU, alu, 0) X(ALU, alu, 1) X(ALU, alu, 2) X(ALU, alu, 3)    \
  X(ALU, alu, 4) X(ALU, alu, 5) X(ALU, alu, 6) X(ALU, alu, 7)    \
  X(ALU, alu, 8) X(ALU, alu, 9) X(ALU, alu, 10) X(ALU, alu, 11)  \
  X(ALU, alu, 12) X(ALU, alu, 13)

// Multiplier (0 to 5) and divider (6 to 11): all eight operations.
#define STL_PARTS_MULDIV(X)                                         \
  X(MULDIV, muldiv, 0) X(MULDIV, muldiv, 1) X(MULDIV, muldiv, 2)    \
  X(MULDIV, muldiv, 3) X(MULDIV, muldiv, 4) X(MULDIV, muldiv, 5)    \
  X(MULDIV, muldiv, 6) X(MULDIV, muldiv, 7) X(MULDIV, muldiv, 8)    \
  X(MULDIV, muldiv, 9) X(MULDIV, muldiv, 10) X(MULDIV, muldiv, 11)

// Control and status registers (0, 1, 7), the two counters (1 to 5), how long
// an instruction takes (6).
#define STL_PARTS_CSR(X)                                       \
  X(CSR, csr, 0) X(CSR, csr, 1) X(CSR, csr, 2) X(CSR, csr, 3)  \
  X(CSR, csr, 4) X(CSR, csr, 5) X(CSR, csr, 6) X(CSR, csr, 7)

// Exceptions, in machine mode and in user mode.
#define STL_PARTS_TRAP(X) X(TRAP, trap, 0)

// Bus errors; if stl_config.h has the addresses for them.
#define STL_PARTS_TRAP_BUS(X) X(TRAP, trap, 1)

// Interrupts, wfi, the non-maskable one; if stl_config.h has a way to raise them.
#define STL_PARTS_IRQ(X) X(IRQ, irq, 0)

// Loads and stores: every width, offset and alignment.
#define STL_PARTS_LOADSTORE(X) X(LOADSTORE, loadstore, 0)

// Jumps, branches and the return addresses they leave.
#define STL_PARTS_BRANCH(X) X(BRANCH, branch, 0)

// Decoder: the encodings next to the valid ones are refused.
#define STL_PARTS_DECODE(X)                                                            \
  X(DECODE, decode, 0) X(DECODE, decode, 1) X(DECODE, decode, 2) X(DECODE, decode, 3)  \
  X(DECODE, decode, 4)

// Zcb, if the core has it.
#define STL_PARTS_ZCB(X) X(ZC, zc, 0)

// Zcmp, if the core has it.
#define STL_PARTS_ZCMP(X)                              \
  X(ZC, zc, 1) X(ZC, zc, 2) X(ZC, zc, 3) X(ZC, zc, 4)  \
  X(ZC, zc, 5) X(ZC, zc, 6) X(ZC, zc, 7)

// Physical memory protection, if the core has it.
#define STL_PARTS_PMP(X)                                           \
  X(PMP, pmp, 0) X(PMP, pmp, 1) X(PMP, pmp, 2) X(PMP, pmp, 3)      \
  X(PMP, pmp, 4) X(PMP, pmp, 5) X(PMP, pmp, 6) X(PMP, pmp, 7)      \
  X(PMP, pmp, 8) X(PMP, pmp, 9) X(PMP, pmp, 10) X(PMP, pmp, 11)    \
  X(PMP, pmp, 12) X(PMP, pmp, 13) X(PMP, pmp, 14) X(PMP, pmp, 15)  \
  X(PMP, pmp, 16) X(PMP, pmp, 17) X(PMP, pmp, 18) X(PMP, pmp, 19)  \
  X(PMP, pmp, 20) X(PMP, pmp, 21) X(PMP, pmp, 22) X(PMP, pmp, 23)  \
  X(PMP, pmp, 24) X(PMP, pmp, 25) X(PMP, pmp, 26) X(PMP, pmp, 27)  \
  X(PMP, pmp, 28) X(PMP, pmp, 29) X(PMP, pmp, 30) X(PMP, pmp, 31)  \
  X(PMP, pmp, 32) X(PMP, pmp, 33) X(PMP, pmp, 34) X(PMP, pmp, 35)  \
  X(PMP, pmp, 36) X(PMP, pmp, 37) X(PMP, pmp, 38) X(PMP, pmp, 39)  \
  X(PMP, pmp, 40) X(PMP, pmp, 41) X(PMP, pmp, 42) X(PMP, pmp, 43)  \
  X(PMP, pmp, 44) X(PMP, pmp, 45)

// Zba, Zbb, Zbs, if the core has them, and with them Zbc, Zbkb, Zbkx.
#define STL_PARTS_BITMANIP(X)                                                 \
  X(BITMANIP, bitmanip, 0) X(BITMANIP, bitmanip, 1) X(BITMANIP, bitmanip, 2)  \
  X(BITMANIP, bitmanip, 3) X(BITMANIP, bitmanip, 4) X(BITMANIP, bitmanip, 5)

// Flow counter
//
// A return value of 0 says a part passed only if the part was run. Every part
// adds STL_FLOW_ENTER(id) to the word stl_flow when it starts and
// STL_FLOW_EXIT(id) just before it returns, where id is its number. A part
// that was skipped, left early, or entered somewhere in the middle leaves
// stl_flow changed by something other than STL_FLOW_STEP(id).
#define STL_FLOW_ENTER(id) (0x1e2d0000 + (id))
#define STL_FLOW_EXIT(id) (0x00003c4b + ((id) << 16))
#define STL_FLOW_STEP(id) (STL_FLOW_ENTER(id) + STL_FLOW_EXIT(id))

#ifndef __ASSEMBLER__
#include <stdint.h>

// Every part there is. What the core or the system does not have is declared,
// but not built.
#define STL_DECLARE(TEST, test, n) uint32_t stl_##test##_##n(void);
STL_PARTS_REGFILE(STL_DECLARE)
STL_PARTS_ALU(STL_DECLARE)
STL_PARTS_MULDIV(STL_DECLARE)
STL_PARTS_CSR(STL_DECLARE)
STL_PARTS_TRAP(STL_DECLARE)
STL_PARTS_TRAP_BUS(STL_DECLARE)
STL_PARTS_IRQ(STL_DECLARE)
STL_PARTS_LOADSTORE(STL_DECLARE)
STL_PARTS_BRANCH(STL_DECLARE)
STL_PARTS_DECODE(STL_DECLARE)
STL_PARTS_ZCB(STL_DECLARE)
STL_PARTS_ZCMP(STL_DECLARE)
STL_PARTS_PMP(STL_DECLARE)
STL_PARTS_BITMANIP(STL_DECLARE)

extern volatile uint32_t stl_flow;

// Run one part, with interrupts off, and check the flow counter:
//
//   stl_run(stl_alu_3, STL_FLOW_STEP(STL_PART(ALU, 3)))
//
// Returns STL_PASS only if the part returned it and stl_flow moved by
// `flow_step`, which is STL_FLOW_STEP of the part's number. The two are ORed
// together rather than tested one after the other, for the reason given at
// the top. Interrupts are on again afterwards if they were before: one that
// came in the meantime is taken then.
static inline uint32_t stl_run(uint32_t (*part)(void), uint32_t flow_step) {
  uint32_t mie;
  __asm__ volatile("csrrci %0, mstatus, 8" : "=r"(mie) : : "memory");
  uint32_t before = stl_flow;
  uint32_t result = part();
  result |= (stl_flow - before) ^ flow_step;
  __asm__ volatile("csrs mstatus, %0" : : "r"(mie & 8) : "memory");
  return result;
}
#endif

#endif  // STL_H_
