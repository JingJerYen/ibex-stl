// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Control and status register test.
//
//   uint32_t stl_csr(void);   STL_PASS, or what differs in the signature
//
// Three parts:
//   1. The registers that hold a constant in this configuration are read, and
//      the writable ones among them are written first: they must not take it.
//   2. The registers that hold state get patterns through each of the six CSR
//      instructions and are read back.
//   3. The two counters are stopped, written and read back, and then made to
//      count across every carry of their 64 bits.
//
// What the test changes, and puts back before it returns: mstatus, mie,
// mtvec, mscratch, mepc, mcause, mtval, mcounteren, mcountinhibit, the Ibex
// register cpuctrlsts, mcycle and minstret. The two counters do not count
// while the test runs, so they come back behind by the length of the test.
// While mtvec holds a pattern, a trap has nowhere to go: the test is short
// there, but a non-maskable interrupt at that moment is lost.
//
// What goes into the signature depends on the configuration of the core:
// mvendorid, mimpid, mhartid and misa are read like everything else. The
// expected value is the one of the configuration in tb/stl_core.sv.
//
// mcycle counts cycles, and how many cycles a few instructions take is not
// the same in every system. Its carries are therefore checked above bit 8
// only: the test assumes that three instructions take fewer than 256 cycles.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"

  .option norvc

#define CSR_CPUCTRLSTS 0x7c0
#define CSR_SECURESEED 0x7c1

#define MSTATUS_MIE 0x8

// Fold a4 into the signature. The test folds some five hundred values, so
// this once is a subroutine: a7 is its link register.
.macro FOLD
  jal  a7, stl_csr_fold
.endm

// Fold a register that only has to be read.
.macro CSR_READ csr
  csrr a4, \csr
  FOLD
.endm

// The same for every register from `first` to `last`.
.macro CSR_READ_RANGE first, last
  .set stl_csr_no, \first
  .rept \last - \first + 1
  CSR_READ stl_csr_no
  .set stl_csr_no, stl_csr_no + 1
  .endr
.endm

// A register that can be written but holds a constant: set every bit, clear
// every bit, and fold what it read each time.
.macro CSR_CONST csr
  li    a3, -1
  csrrs a4, \csr, a3
  FOLD
  csrrc a4, \csr, a3
  FOLD
  CSR_READ \csr
.endm

.macro CSR_CONST_RANGE first, last
  .set stl_csr_no, \first
  .rept \last - \first + 1
  CSR_CONST stl_csr_no
  .set stl_csr_no, stl_csr_no + 1
  .endr
.endm

// Write a pattern and fold what is read back.
.macro CSR_PATTERN csr, pattern
  li   a3, \pattern
  csrw \csr, a3
  CSR_READ \csr
.endm

// A register that holds state: patterns through csrrw, then the set and
// clear forms, then the three forms that take their operand from the
// instruction. Leaves the register at 0.
.macro CSR_PATTERNS csr
  CSR_PATTERN \csr, 0xffffffff
  CSR_PATTERN \csr, 0x00000000
  CSR_PATTERN \csr, 0x55555555
  CSR_PATTERN \csr, 0xaaaaaaaa
  li    a3, 0x33333333
  csrrw a4, \csr, a3               // reads the pattern before
  FOLD
  li    a3, 0x0f0f0f0f
  csrrs a4, \csr, a3
  FOLD
  CSR_READ \csr
  li    a3, 0x00ff00ff
  csrrc a4, \csr, a3
  FOLD
  CSR_READ \csr
  csrrwi a4, \csr, 0x15
  FOLD
  csrrsi a4, \csr, 0x0a
  FOLD
  csrrci a4, \csr, 0x1c
  FOLD
  csrrwi a4, \csr, 0
  FOLD
.endm

// The same, on a register the application uses: put it back afterwards.
.macro CSR_STATE csr
  csrr t3, \csr
  CSR_PATTERNS \csr
  csrw \csr, t3
.endm

// Count from 2^k - 1 for every k: each start value has k ones below a zero,
// so one step carries through exactly k bits. `shift` drops the low bits of
// the result from the signature, for a counter whose steps cannot be told.
// With `running`, the counter is also read while it counts. In a core with
// a writeback stage that read returns the value the counter is about to
// take, over a path of its own; in this configuration it changes nothing.
// The counter must be stopped, and `inhibit` is its bit in mcountinhibit.
.macro CSR_COUNT csr, csrh, inhibit, first_lo, shift, running
  li   a5, \first_lo               // start value, low half
  li   a6, 0                       // and high half
  li   t2, 0
1:
  csrw \csr, a5
  csrw \csrh, a6
  csrci mcountinhibit, \inhibit    // count ...
  .if \running
  csrr a4, \csr
  FOLD
  csrr a4, \csrh
  FOLD
  .else
  addi zero, zero, 0
  .endif
  csrsi mcountinhibit, \inhibit    // ... and stop
  csrr a4, \csr
  srli a4, a4, \shift
  FOLD
  csrr a4, \csrh
  FOLD
  // next start value: shift a one in from below
  srli t0, a5, 31
  slli a6, a6, 1
  or   a6, a6, t0
  slli a5, a5, 1
  ori  a5, a5, 1
  addi t1, a6, 1
  bnez t1, 1b                      // until the high half is all ones ...
  addi t2, t2, 1
  li   t0, 2
  bltu t2, t0, 1b                  // ... and once more with that value
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_csr_save:
  .space 4 * 4

  .section .text
stl_csr_fold:
  SIG_ACC a0, a4, a1
  jr   a7

  .globl stl_csr
  .type stl_csr, @function
stl_csr:
  STL_ENTER STL_ID_CSR

  li   a0, 0                       // signature

  // No interrupt may be taken while mie and mstatus hold patterns.
  csrrci t4, mstatus, MSTATUS_MIE  // t4: mstatus as it was
  csrrw  t5, mie, zero             // t5: mie as it was

  // ---------------------------------------------------------------------
  // 1. Constants
  // ---------------------------------------------------------------------
  CSR_READ mvendorid
  CSR_READ marchid
  CSR_READ mimpid
  CSR_READ mhartid
  CSR_READ 0xf15                   // mconfigptr
  CSR_CONST misa
  CSR_CONST 0x310                  // mstatush
  CSR_CONST 0x30a                  // menvcfg
  CSR_CONST 0x31a                  // menvcfgh
  CSR_CONST CSR_SECURESEED
  // No performance counters beyond the two below: their registers read 0.
  CSR_CONST_RANGE 0x323, 0x33f     // mhpmevent3-31
  CSR_CONST_RANGE 0xb03, 0xb1f     // mhpmcounter3-31
  CSR_CONST_RANGE 0xb83, 0xb9f     // mhpmcounter3h-31h
  CSR_READ_RANGE  0xc03, 0xc1f     // hpmcounter3-31
  CSR_READ_RANGE  0xc83, 0xc9f     // hpmcounter3h-31h

  // ---------------------------------------------------------------------
  // 2. State
  // ---------------------------------------------------------------------
  CSR_STATE mscratch
  CSR_STATE mepc
  CSR_STATE mtval
  CSR_STATE mcause
  CSR_STATE mtvec
  CSR_STATE mcounteren
  CSR_STATE CSR_CPUCTRLSTS
  // mie is 0 here, so nothing is taken whatever mstatus holds; and mstatus
  // has its interrupt enable off again before mie gets its patterns.
  CSR_PATTERNS mstatus
  li   t0, ~MSTATUS_MIE
  and  t0, t4, t0
  csrw mstatus, t0
  CSR_PATTERNS mie

  // ---------------------------------------------------------------------
  // 3. Counters
  // ---------------------------------------------------------------------
  // Both counters are stopped before anything else and their values put
  // aside: a caller that had them stopped gets them back to the count.
  csrrsi t6, mcountinhibit, 5      // t6: mcountinhibit as it was
  la   t3, stl_csr_save
  csrr t0, mcycle
  sw   t0, 0(t3)
  csrr t0, mcycleh
  sw   t0, 4(t3)
  csrr t0, minstret
  sw   t0, 8(t3)
  csrr t0, minstreth
  sw   t0, 12(t3)

  CSR_PATTERNS mcountinhibit
  li   t0, 5
  csrw mcountinhibit, t0           // both counters stopped

  CSR_PATTERNS mcycle
  CSR_PATTERNS mcycleh
  CSR_PATTERNS minstret
  CSR_PATTERNS minstreth

  // The same counters through their read-only names.
  li   a3, 0x5a5a5a5a
  csrw mcycle, a3
  csrw minstreth, a3
  not  a3, a3
  csrw mcycleh, a3
  csrw minstret, a3
  CSR_READ cycle
  CSR_READ cycleh
  CSR_READ instret
  CSR_READ instreth

  CSR_COUNT minstret, minstreth, 4, 0, 0, 1
  CSR_COUNT mcycle, mcycleh, 1, 0xff, 8, 0

  la   t3, stl_csr_save
  lw   t0, 0(t3)
  csrw mcycle, t0
  lw   t0, 4(t3)
  csrw mcycleh, t0
  lw   t0, 8(t3)
  csrw minstret, t0
  lw   t0, 12(t3)
  csrw minstreth, t0
  csrw mcountinhibit, t6

  csrw mie, t5
  csrw mstatus, t4

  STL_RETURN STL_ID_CSR, STL_EXPECTED_CSR
  .size stl_csr, . - stl_csr
