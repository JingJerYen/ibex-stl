// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Self-test library for the Ibex core: the interface.
//
// Every test is a function of its own. It takes no arguments and returns
// STL_PASS, or anything else if the core did not behave as a fault-free one.
// The tests do not depend on one another: call any of them, in any order.
//
// How a test decides
//   It folds every result it produces into a 32-bit signature and returns
//   that signature XORed with the value a fault-free core produces
//   (stl_expected.h). The result is 0 when the two agree, and what differs
//   between them otherwise; no comparison is made on the way.
//
// What the caller has to provide
//   - Machine mode, with interrupts off while a test runs, and not from a
//     trap handler. Some tests use every register, the stack pointer
//     included; some change control and status registers and put them back.
//   - A watchdog and a handler for unexpected traps. A fault can make a test
//     hang or trap instead of returning.
//   - A check of the flow counter, below. stl_run() does it.
//   - For stl_trap and stl_irq, what stl_config.h asks for. These two,
//     stl_decode and stl_pmp take traps of their own through a vector of
//     their own.
//   - For stl_pmp, a PMP in which nothing is locked for good: see the test.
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

// One number per test.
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

// Flow counter
//
// A return value of 0 says a test passed only if the test was run. Every test
// adds STL_FLOW_ENTER(id) to the word stl_flow when it starts and
// STL_FLOW_EXIT(id) just before it returns. A test that was skipped, left
// early, or entered somewhere in the middle leaves stl_flow changed by
// something other than STL_FLOW_STEP(id).
#define STL_FLOW_ENTER(id) (0x1e2d0000 + (id))
#define STL_FLOW_EXIT(id) (0x00003c4b + ((id) << 16))
#define STL_FLOW_STEP(id) (STL_FLOW_ENTER(id) + STL_FLOW_EXIT(id))

#ifndef __ASSEMBLER__
#include <stdint.h>

uint32_t stl_regfile(void);  // register file: every bit, the write decoder, both read ports
uint32_t stl_alu(void);      // ALU: arithmetic, logic, shifts, comparisons, branches; 16-bit forms
uint32_t stl_muldiv(void);   // multiplier and divider: all eight operations
uint32_t stl_csr(void);      // control and status registers, the two counters, instruction timing
uint32_t stl_trap(void);     // exceptions, in machine mode and in user mode; bus errors
uint32_t stl_irq(void);      // interrupts, wfi, the non-maskable one; see stl_config.h
uint32_t stl_loadstore(void);  // loads and stores: every width, offset and alignment
uint32_t stl_branch(void);   // jumps, branches and the return addresses they leave
uint32_t stl_decode(void);   // decoder: the encodings next to the valid ones are refused
uint32_t stl_zc(void);       // Zcb, Zcmp; there only if the core has them, see stl_config.h
uint32_t stl_pmp(void);      // physical memory protection; there only if the core has it
uint32_t stl_bitmanip(void);  // Zba, Zbb, Zbs, or with them Zbc, Zbkb, Zbkx; the same

extern volatile uint32_t stl_flow;

// Run one test and check the flow counter. Returns STL_PASS only if the test
// returned it and stl_flow moved by `flow_step`, which is STL_FLOW_STEP of
// the test's number. The two are ORed together rather than tested one after
// the other, for the reason given at the top.
static inline uint32_t stl_run(uint32_t (*test)(void), uint32_t flow_step) {
  uint32_t before = stl_flow;
  uint32_t result = test();
  return result | ((stl_flow - before) ^ flow_step);
}
#endif

#endif  // STL_H_
