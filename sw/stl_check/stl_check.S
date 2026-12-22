// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// A check of the library, not a part of it: does every part of every test
// leave the caller's state as it found it?
//
// Each part is called twice, the second time with every bit of the caller's
// state the other way round and with the parts in the opposite order. Around
// a call, this program
//   - fills the library's memory (.stl_data) with a pattern, so that no part
//     can rely on what was there, on a start-up code or on another part;
//   - gives the callee-saved registers, gp and tp values of their own, and
//     the control and status registers a part may touch as well;
//   - has the testbench report every write to the RAM outside .stl_data (the
//     write guard), which covers the stack;
//   - and afterwards compares: the registers, the stack pointer, the control
//     and status registers, the result (it must be a pass, whatever state the
//     caller was in) and the flow counter.
//
// The counters are compared exactly in the round that has them stopped. In
// the other round they run, and must have gone forward by no more than a part
// can take.
//
// The first difference ends the run as a failure with
//   signature = number of the part << 16 | round << 8 | what differed
// where the number is STL_PART(TEST, n) and what differed is an ITEM_ below.
// `make golden` runs this and wants a pass without a line from the guard.

#include "stl.h"
#include "stl_config.h"
#include "stl_tb.h"

  .option norvc

#define ITEM_RESULT 0x01   // the part did not return STL_PASS
#define ITEM_FLOW   0x02   // the flow counter did not move by the part's step
#define ITEM_SP     0x03
#define ITEM_REG    0x40   // + number of the register (x3 is gp, x8 is s0 ...)
#define ITEM_CSR    0x80   // + index in the list at check_csr_read

// The list of the parts, in the order of stl_config.h.
#define PART_FUNCTION 0
#define PART_ID 4
#define PART_FLOW_STEP 8
#define PART_SIZE 12
#define ENTRY(TEST, test, n) \
  .word stl_##test##_##n, STL_PART(TEST, n), STL_FLOW_STEP(STL_PART(TEST, n));

  .section .rodata
  .balign 4
check_parts:
  STL_PARTS(ENTRY)
check_parts_end:

// The calling convention's saved registers, and gp and tp, which a library
// has no business changing. `m` gets the name and the number.
.macro FOR_SAVED m, arg
  \m gp, 3, \arg
  \m tp, 4, \arg
  \m s0, 8, \arg
  \m s1, 9, \arg
  \m s2, 18, \arg
  \m s3, 19, \arg
  \m s4, 20, \arg
  \m s5, 21, \arg
  \m s6, 22, \arg
  \m s7, 23, \arg
  \m s8, 24, \arg
  \m s9, 25, \arg
  \m s10, 26, \arg
  \m s11, 27, \arg
.endm

// A value of its own for every register; `inv` turns every bit round.
#define REG_VALUE(n, inv) ((0x5ac30000 + (n) * 0x00010409) ^ (inv))

.macro SET_REG reg, n, inv
  li   \reg, REG_VALUE(\n, \inv)
.endm

.macro CHECK_REG reg, n, inv
  li   t0, REG_VALUE(\n, \inv)
  li   a0, ITEM_REG + \n
  bne  \reg, t0, check_fail
.endm

// One call of the part that check_next points to in the list of them. a1 holds
// the number of the part and the round for the report.
//
//   round     0 or 1
//   inv       0 or 0xffffffff, the same
//   mstatus, mie, counteren, inhibit, counter_hi, counter_lo
//             the caller's state in this round
.macro CHECK_PART round, inv, vectors, mstatus, mie, counteren, inhibit, counter_hi, counter_lo
  la   t0, check_next
  lw   t0, 0(t0)
  lw   t1, PART_ID(t0)
  li   t0, STL_CTRL_BASE
  sw   t1, STL_REG_TEST_ID(t0)

  // The library's memory holds anything.
  la   t0, _stl_data_start
  la   t1, _stl_data_end
  li   t2, 0x9e3779b9 ^ \inv
1:
  bgeu t0, t1, 2f
  sw   t2, 0(t0)
  addi t0, t0, 4
  j    1b
2:

  // The caller's control and status registers.
  la   t0, \vectors
  csrw mtvec, t0
  li   t0, \mstatus
  csrw mstatus, t0
  li   t0, \mie
  csrw mie, t0
  li   t0, 0x3c5a9600 ^ \inv
  csrw mscratch, t0
  li   t0, 0x69c3a55c ^ \inv
  csrw mepc, t0
  li   t0, 0x96a5c33c ^ \inv
  csrw mcause, t0
  li   t0, 0xc3965aa5 ^ \inv
  csrw mtval, t0
  li   t0, \counteren
  csrw mcounteren, t0
  li   t0, 5
  csrw mcountinhibit, t0           // stopped while they are set
  li   t0, \counter_lo
  csrw mcycle, t0
  csrw minstret, t0
  li   t0, \counter_hi
  csrw mcycleh, t0
  csrw minstreth, t0
  li   t0, \inhibit
  csrw mcountinhibit, t0

  la   a2, check_before
  jal  ra, check_csr_read
  la   t0, check_sp
  sw   sp, 0(t0)
  la   t0, stl_flow
  lw   t1, 0(t0)
  la   t0, check_flow
  sw   t1, 0(t0)
  FOR_SAVED SET_REG, \inv

  li   t0, STL_CTRL_BASE
  la   t1, _stl_data_start
  sw   t1, STL_REG_GUARD_LO(t0)
  la   t1, _stl_data_end
  sw   t1, STL_REG_GUARD_HI(t0)
  la   t0, check_next
  lw   t0, 0(t0)
  lw   t0, PART_FUNCTION(t0)
  jalr ra, 0(t0)
  li   t0, STL_CTRL_BASE
  sw   zero, STL_REG_GUARD_HI(t0)
  sw   a0, STL_REG_TEST_SIG(t0)

  la   t0, check_next
  lw   t0, 0(t0)
  lw   a1, PART_ID(t0)
  slli a1, a1, 16
  ori  a1, a1, \round << 8
  addi t1, a0, 0
  li   a0, ITEM_RESULT
  bnez t1, check_fail
  FOR_SAVED CHECK_REG, \inv
  la   t0, check_sp
  lw   t0, 0(t0)
  li   a0, ITEM_SP
  bne  sp, t0, check_fail
  la   t0, stl_flow
  lw   t1, 0(t0)
  la   t0, check_flow
  lw   t0, 0(t0)
  sub  t1, t1, t0
  la   t0, check_next
  lw   t0, 0(t0)
  lw   t0, PART_FLOW_STEP(t0)
  li   a0, ITEM_FLOW
  bne  t1, t0, check_fail

  la   a2, check_after
  jal  ra, check_csr_read
  li   a3, \inhibit
  jal  ra, check_csr_compare
.endm

  .section .bss
  .balign 4
check_sp:
  .space 4
check_flow:
  .space 4
check_next:
  .space 4
#ifdef STL_CFG_PMP
#define NUM_CSRS (11 + 21)
#define PMP_CSRS , 0x747, pmpcfg0, pmpcfg1, pmpcfg2, pmpcfg3, \
                 pmpaddr0, pmpaddr1, pmpaddr2, pmpaddr3, pmpaddr4, pmpaddr5, pmpaddr6, pmpaddr7, \
                 pmpaddr8, pmpaddr9, pmpaddr10, pmpaddr11, pmpaddr12, pmpaddr13, pmpaddr14, pmpaddr15
#else
#define NUM_CSRS 11
#define PMP_CSRS
#endif
#define NUM_COUNTERS 4
check_before:
  .space 4 * (NUM_CSRS + NUM_COUNTERS)
check_after:
  .space 4 * (NUM_CSRS + NUM_COUNTERS)

  .section .text

// Two vector tables, so that mtvec has two values to hold. Nothing here
// takes a trap on purpose.
  .balign 256
check_vectors_0:
  .rept 32
  j    check_trap
  .endr
  .balign 256
check_vectors_1:
  .rept 32
  j    check_trap
  .endr

check_trap:
  li   t0, STL_CTRL_BASE
  csrr t1, mcause
  sw   t1, STL_REG_SIGNATURE(t0)
  li   t1, STL_STATUS_TRAP
  sw   t1, STL_REG_STATUS(t0)
1:
  j    1b

// a0 = what differed, a1 = part and round.
check_fail:
  or   a0, a0, a1
  li   t0, STL_CTRL_BASE
  sw   zero, STL_REG_GUARD_HI(t0)
  sw   a0, STL_REG_SIGNATURE(t0)
  li   t1, STL_STATUS_FAIL
  sw   t1, STL_REG_STATUS(t0)
1:
  j    1b

// Read the control and status registers into the words at a2: first those
// that must come back as they were, then the four halves of the counters.
// Uses t0.
check_csr_read:
  .set check_i, 0
  .irp csr, mstatus, mie, mtvec, mscratch, mepc, mcause, mtval, mcounteren, mcountinhibit, \
            0x7c0, mip PMP_CSRS, mcycle, mcycleh, minstret, minstreth
  csrr t0, \csr
  sw   t0, 4 * check_i(a2)
  .set check_i, check_i + 1
  .endr
  ret

// Compare check_after with check_before. a3 = the caller's mcountinhibit.
// Uses t0-t2, a0, a2.
check_csr_compare:
  la   a2, check_before
  li   a0, ITEM_CSR
1:
  lw   t0, 0(a2)
  lw   t1, 4 * (NUM_CSRS + NUM_COUNTERS)(a2)
  bne  t0, t1, check_fail
  addi a2, a2, 4
  addi a0, a0, 1
  li   t0, ITEM_CSR + NUM_CSRS
  bne  a0, t0, 1b

  // mcycle, then minstret: the high half as it was. The low half as well if
  // the counter is stopped (bit 0, bit 2 of mcountinhibit); if it runs, ahead
  // by less than 2^24.
  li   t2, 1
2:
  lw   t0, 4(a2)
  lw   t1, 4 * (NUM_CSRS + NUM_COUNTERS) + 4(a2)
  addi a0, a0, 1
  bne  t0, t1, check_fail
  addi a0, a0, -1
  lw   t0, 0(a2)
  lw   t1, 4 * (NUM_CSRS + NUM_COUNTERS)(a2)
  sub  t1, t1, t0
  and  t0, a3, t2
  bnez t0, 3f
  srli t1, t1, 24
3:
  bnez t1, check_fail
  addi a2, a2, 8
  addi a0, a0, 2
  slli t2, t2, 2
  li   t0, 16
  bne  t2, t0, 2b
  ret

  .globl main
main:
#ifdef STL_CFG_PMP
  // In round 1 loads and stores are those of user mode (MPRV), so an entry of
  // the PMP has to allow them. This is entry 1, over the whole address space.
  // The others hold values that stl_trap and stl_pmp have to put back. Entry 0
  // is off; those from 2 on refuse nothing, as entry 1 comes before them.
  .set i, 0
  .rept 16
  li   t0, 0x15a5a5a5 + i * 0x02040811
  csrw 0x3b0 + i, t0               // pmpaddr0 and on
  .set i, i + 1
  .endr
  li   t0, -1
  csrw pmpaddr1, t0
  li   t0, 0x10081f01              // entry 0: only its read bit is set
  csrw pmpcfg0, t0
  li   t0, 0x09111b0c
  csrw pmpcfg1, t0
  li   t0, 0x1c150d18
  csrw pmpcfg2, t0
  li   t0, 0x0f171f14
  csrw pmpcfg3, t0
#endif
  li   t0, STL_CTRL_BASE
  li   t1, STL_STATUS_INJECT_START
  sw   t1, STL_REG_STATUS(t0)

  // Round 0, from the first part to the last.
  la   t0, check_parts
round_0:
  la   t1, check_next
  sw   t0, 0(t1)
  CHECK_PART 0, 0x00000000, check_vectors_0, 0x00201880, 0x7fff0888, 5, 0, \
             0x5a5a5a5a, 0x00001000
  la   t0, check_next
  lw   t0, 0(t0)
  addi t0, t0, PART_SIZE
  la   t1, check_parts_end
  bltu t0, t1, round_0

  // Round 1, from the last one to the first. mstatus: return to user mode,
  // MPRV set; the counters stopped.
round_1:
  addi t0, t0, -PART_SIZE
  la   t1, check_next
  sw   t0, 0(t1)
#ifdef STL_CFG_PMP
  // The PMP test finds an entry of the application locked, with mseccfg.RLB
  // set, which lets it be undone.
  lw   t1, PART_ID(t0)
  srli t1, t1, 8
  li   t2, STL_ID_PMP
  csrwi 0x747, 4
  li   t0, 0x1c150d98
  csrw pmpcfg2, t0
  beq  t1, t2, 1f
  li   t0, 0x1c150d18
  csrw pmpcfg2, t0
  csrwi 0x747, 0
1:
#endif
  CHECK_PART 1, 0xffffffff, check_vectors_1, 0x00020000, 0x00000000, 0, 5, \
             0xa5a5a5a5, 0xfffff000
  la   t0, check_next
  lw   t0, 0(t0)
  la   t1, check_parts
  bltu t1, t0, round_1

  li   t0, STL_CTRL_BASE
  sw   zero, STL_REG_SIGNATURE(t0)
  li   t1, STL_STATUS_PASS
  sw   t1, STL_REG_STATUS(t0)
1:
  j    1b
