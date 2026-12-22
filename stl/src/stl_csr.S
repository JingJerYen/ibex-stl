// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Control and status register test.
//
//   uint32_t stl_csr_<n>(void);   STL_PASS, or what differs in the signature
//
//   0        The registers that hold a constant in this configuration are
//            read, and the writable ones among them are written first: they
//            must not take it.
//   1        The registers that hold state get patterns through each of the six
//            CSR instructions and are read back. So do the two counters, which
//            are stopped for it.
//   2        minstret counts across every carry of its 64 bits,
//   3 to 5   and so does mcycle, with a third of the start values in each part.
//   6        How many cycles an instruction takes.
//   7        Every register that holds state is filled with ones. The registers
//            that read 0 are read then, and each of the others while it alone
//            holds 0: a read must return the register that was asked for and
//            nothing of another one.
//
// What the parts change, and put back before they return: mstatus, mie, mtvec,
// mscratch, mepc, mcause, mtval, mcounteren and the Ibex register cpuctrlsts
// (1, 6 and 7), mcountinhibit, mcycle and minstret (1 to 7). The two counters
// do not count during a part that changes them, so they come back behind by the
// length of it. While mtvec holds a pattern, a trap has nowhere to go: a
// non-maskable interrupt at that moment is lost.
//
// What goes into the signature depends on the configuration of the core:
// mvendorid, mimpid, mhartid and misa are read like everything else. The
// expected value is the one of the configuration in tb/stl_core.sv.
//
// mcycle counts cycles, and how many cycles an instruction takes is not the
// same in every system. The test has it count for exactly one cycle, between
// two instructions that the core has fetched long before it gets to them, and
// for the cycles of one instruction between two such. It assumes that the
// fetch of an instruction takes fewer than 32 cycles.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"

  .option norvc

#define CSR_CPUCTRLSTS 0x7c0
#define CSR_SECURESEED 0x7c1

#define MSTATUS_MIE 0x8

// Fold a4 into the signature. The test folds some five hundred values, so
// here this is a subroutine: a7 is its link register.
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

// The set and the clear form on a register that holds `old`, with `operand`.
.macro CSR_SET_CLEAR csr, old, operand
  li    a3, \old
  csrw  \csr, a3
  li    a3, \operand
  csrrs a4, \csr, a3
  FOLD
  CSR_READ \csr
  li    a3, \old
  csrw  \csr, a3
  li    a3, \operand
  csrrc a4, \csr, a3
  FOLD
  CSR_READ \csr
.endm

// Count from 2^k - 1, for t2 values of k in a row; the first start value is in
// a5 and a6. Each has k ones below a zero, so one step carries through exactly
// k bits. The counter must be stopped, and `inhibit` is its bit in
// mcountinhibit.
//
// With `cycles` the counter is one that counts cycles. It is let go for the
// one cycle between the instruction that starts it and the one right behind
// that stops it, which is one cycle only if the second instruction is there
// when the first is done. Three divisions in front see to that: while they
// are worked on, some hundred cycles, the core fetches ahead.
// Without `cycles` the counter is one that counts instructions, and is read
// while it counts as well. In a core with a writeback stage that read returns
// the value the counter is about to take, over a path of its own; in this
// configuration it changes nothing.
.macro CSR_COUNT csr, csrh, inhibit, cycles
1:
  csrw \csr, a5                    // start value, low half
  csrw \csrh, a6                   // and high half
  .if \cycles
  // Stopped is stopped: two reads, a cycle apart, return the same. The bit
  // above the ones is the one that would move.
  csrr a4, \csr
  csrr t0, \csr
  xor  a4, a4, t0
  csrr t0, \csrh
  csrr t1, \csrh
  xor  t0, t0, t1
  or   a4, a4, t0
  FOLD
  ori  t1, a5, 1                   // not 0: a division by 0 is over at once
  li   a3, -1
  div  t0, a5, t1
  div  t0, a5, t1
  div  t0, a5, t1
  csrci mcountinhibit, \inhibit    // count ...
  // ... and stop. All ones are on their way to the registers in that cycle,
  // and the counter must take none of them: it counts, it is not written.
  csrs mcountinhibit, a3
  .else
  csrci mcountinhibit, \inhibit    // count ...
  csrr a4, \csr
  FOLD
  csrr a4, \csrh
  FOLD
  csrsi mcountinhibit, \inhibit    // ... and stop
  .endif
  csrr a4, \csr
  FOLD
  csrr a4, \csrh
  FOLD
  // next start value: shift a one in from below
  srli t0, a5, 31
  slli a6, a6, 1
  or   a6, a6, t0
  slli a5, a5, 1
  ori  a5, a5, 1
  addi t2, t2, -1
  bnez t2, 1b
.endm

// Count the cycles of `insn`, with the counter stopped before and after.
// As in CSR_COUNT, three divisions in front let the core fetch the three
// instructions between them before it gets there. a3 must hold all ones.
// 779 is the instruction behind `insn`, for a branch to have a target.
.macro CSR_TIME insn:vararg
  csrw mcycle, zero
  div  t0, a3, a3
  div  t0, a3, a3
  div  t0, a3, a3
  csrci mcountinhibit, 1
  \insn
779:
  csrs mcountinhibit, a3
  CSR_READ mcycle
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_csr_save:
  .space 4 * 4

  .section .text
  // The instructions that are timed must each lie in one word of memory.
  .balign 4
stl_csr_fold:
  SIG_ACC a0, a4, a1
  jr   a7

// Stop both counters and put their values aside: a caller that had them
// stopped gets them back to the count. t6 = mcountinhibit as it was. Uses t0
// and t3. Returns to a7.
stl_csr_stop:
  csrrsi t6, mcountinhibit, 5
  la   t3, stl_csr_save
  csrr t0, mcycle
  sw   t0, 0(t3)
  csrr t0, mcycleh
  sw   t0, 4(t3)
  csrr t0, minstret
  sw   t0, 8(t3)
  csrr t0, minstreth
  sw   t0, 12(t3)
  jr   a7

// Put everything back that stl_csr_stop put aside. The counters are stopped.
stl_csr_resume:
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
  jr   a7

// No interrupt may be taken while mie and mstatus hold patterns.
.macro INTERRUPTS_OFF
  csrrci t4, mstatus, MSTATUS_MIE  // t4: mstatus as it was
  csrrw  t5, mie, zero             // t5: mie as it was
.endm
.macro INTERRUPTS_BACK
  csrw mie, t5
  csrw mstatus, t4
.endm

// ---------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------
STL_PART_BEGIN(CSR, csr, 0)
  li   a0, 0                       // signature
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
STL_PART_END(CSR, csr, 0)

// ---------------------------------------------------------------------
// State
// ---------------------------------------------------------------------
STL_PART_BEGIN(CSR, csr, 1)
  li   a0, 0                       // signature
  INTERRUPTS_OFF
  CSR_STATE mscratch
  // What a set or a clear writes is worked out once, for all registers:
  // from the bit the register holds and the bit of the operand. One
  // register that has all 32 bits gets every combination of the two at
  // every bit.
  csrr t3, mscratch
  CSR_SET_CLEAR mscratch, 0x55555555, 0x33333333
  CSR_SET_CLEAR mscratch, 0xaaaaaaaa, 0x33333333
  CSR_SET_CLEAR mscratch, 0x55555555, 0xcccccccc
  CSR_SET_CLEAR mscratch, 0xaaaaaaaa, 0xcccccccc
  csrw mscratch, t3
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
  INTERRUPTS_BACK

  // The counters. Both are stopped before anything else.
  jal  a7, stl_csr_stop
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
  jal  a7, stl_csr_resume
STL_PART_END(CSR, csr, 1)

// ---------------------------------------------------------------------
// Counting
// ---------------------------------------------------------------------
STL_PART_BEGIN(CSR, csr, 2)
  li   a0, 0                       // signature
  jal  a7, stl_csr_stop
  li   a5, 0
  li   a6, 0
  li   t2, 65                      // up to all ones in both halves
  CSR_COUNT minstret, minstreth, 4, 0
  // An instruction that writes minstret is not counted; one that writes a
  // register with an address next to it is.
  csrw minstret, zero
  csrw minstreth, zero
  csrci mcountinhibit, 4
  .irp csr, 0xb00, 0xb03, 0xb06, 0xb0a, 0xb12, 0xb80, 0xb83, 0xb86, 0xb8a, 0xb92
  csrw \csr, zero
  .endr
  csrsi mcountinhibit, 4
  CSR_READ minstret
  jal  a7, stl_csr_resume
STL_PART_END(CSR, csr, 2)

// Returns to t4.
stl_csr_count_cycles:
  li   a0, 0                       // signature
  jal  a7, stl_csr_stop
  CSR_COUNT mcycle, mcycleh, 1, 1
  jal  a7, stl_csr_resume
  jr   t4

STL_PART_BEGIN(CSR, csr, 3)
  li   a5, 0
  li   a6, 0
  li   t2, 22
  jal  t4, stl_csr_count_cycles
STL_PART_END(CSR, csr, 3)

STL_PART_BEGIN(CSR, csr, 4)
  li   a5, (1 << 22) - 1
  li   a6, 0
  li   t2, 22
  jal  t4, stl_csr_count_cycles
STL_PART_END(CSR, csr, 4)

STL_PART_BEGIN(CSR, csr, 5)
  li   a5, -1
  li   a6, (1 << (44 - 32)) - 1
  li   t2, 21                      // up to all ones in both halves
  jal  t4, stl_csr_count_cycles
STL_PART_END(CSR, csr, 5)

STL_PART_BEGIN(CSR, csr, 6)
  li   a0, 0                       // signature
  INTERRUPTS_OFF
  jal  a7, stl_csr_stop
  li   a3, -1

  // How long one instruction takes, for those that take the same in every
  // system: no access to memory and no jump. A register write that is not
  // to mscratch or mepc costs a cycle more, in which the core starts over
  // with the instruction behind it.
  li   t2, 0x5a5a5a5a
  csrr t1, mstatus
  CSR_TIME addi t0, a3, 1
  CSR_TIME csrrw t2, mscratch, t2
  CSR_TIME csrrw t2, mscratch, t2  // and back
  CSR_TIME csrrw t2, mepc, t2
  CSR_TIME csrrw t2, mepc, t2
  CSR_TIME csrrw t2, mcause, t2
  CSR_TIME csrrw t2, mcause, t2
  CSR_TIME csrrw t2, mtval, t2
  CSR_TIME csrrw t2, mtval, t2
  CSR_TIME csrrs t0, mscratch, zero
  CSR_TIME csrrs t0, mtval, zero
  CSR_TIME csrw mstatus, t1
  CSR_TIME csrw misa, zero
  CSR_TIME csrw mip, zero
  CSR_TIME csrw mie, zero
  CSR_TIME bltu a3, zero, 779f     // a branch that is not taken
  CSR_TIME mul    t0, a3, t2
  CSR_TIME mulh   t0, a3, t2
  CSR_TIME mulhsu t0, a3, t2
  CSR_TIME mulhu  t0, a3, t2
  CSR_TIME div    t0, a3, t2
  CSR_TIME remu   t0, t2, a3
  CSR_TIME divu   t0, t2, zero     // by zero: no shorter
  jal  a7, stl_csr_resume
  INTERRUPTS_BACK
STL_PART_END(CSR, csr, 6)

// ---------------------------------------------------------------------
// One register among the others
// ---------------------------------------------------------------------
STL_PART_BEGIN(CSR, csr, 7)
  li   a0, 0                       // signature
  INTERRUPTS_OFF
  jal  a7, stl_csr_stop
  csrr t0, mscratch
  csrr t1, mepc
  csrr t2, mtval
  csrr t3, mcause
  csrr a2, mtvec
  csrr a5, mcounteren
  csrr a6, CSR_CPUCTRLSTS
  li   a3, -1
  .irp csr, mscratch, mepc, mtval, mcause, mtvec, mcounteren, CSR_CPUCTRLSTS, mie, \
            mcycle, mcycleh, minstret, minstreth
  csrw \csr, a3
  .endr
  li   a4, ~MSTATUS_MIE
  csrw mstatus, a4                 // mie is all ones now
  // the registers that read 0
  CSR_READ 0x310                   // mstatush
  CSR_READ 0x30a                   // menvcfg
  CSR_READ 0x323                   // mhpmevent3
  CSR_READ 0x33f                   // mhpmevent31
  CSR_READ_RANGE 0xb03, 0xb1f      // mhpmcounter3-31
  CSR_READ_RANGE 0xb83, 0xb9f      // mhpmcounter3h-31h
  CSR_READ 0xc03                   // hpmcounter3
  CSR_READ 0xc9f                   // hpmcounter31h
  // each of the others at 0 among ones
  .irp csr, mscratch, mepc, mtval, mcause, mtvec, mcounteren, CSR_CPUCTRLSTS, mie, \
            mcycle, mcycleh, minstret, minstreth
  csrw \csr, zero
  CSR_READ \csr
  csrw \csr, a3
  .endr
  csrw mstatus, zero
  CSR_READ mstatus
  csrw mie, zero
  li   a4, ~MSTATUS_MIE
  and  a4, t4, a4
  csrw mstatus, a4
  csrw CSR_CPUCTRLSTS, a6
  csrw mcounteren, a5
  csrw mtvec, a2
  csrw mcause, t3
  csrw mtval, t2
  csrw mepc, t1
  csrw mscratch, t0
  jal  a7, stl_csr_resume
  INTERRUPTS_BACK
STL_PART_END(CSR, csr, 7)
