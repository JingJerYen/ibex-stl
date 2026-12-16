// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Interrupt test.
//
//   uint32_t stl_irq(void);   STL_PASS, or what differs in the signature
//
// The test raises the core's interrupts itself, through the register that
// stl_config.h names, and takes them with a handler of its own:
//   1. Each interrupt alone: pending but held off by mstatus, then taken at
//      the instruction after the one that sets the interrupt enable.
//   2. All of them pending and none enabled in mie: nothing is taken.
//   3. All of them pending and enabled: taken one after the other, in the
//      order of their priority.
//   4. All of them pending and one enabled: that one is taken.
//   5. In user mode an enabled interrupt is taken whatever mstatus says.
//   6. wfi sleeps until an interrupt is pending, and does not sleep if one is.
//   7. The non-maskable interrupt, and what its return puts back. Its
//      handler writes mepc, mcause and mstatus and reads them back first.
// The handler folds into the signature which vector was entered, the cause,
// the status register, and whether the saved address is the expected one.
//
// For this the test takes over the trap vector. It changes, and puts back
// before it returns: mtvec, mstatus, mie, mepc, mcause and mtval. It must not
// be called from a trap handler.
//
// The interrupts the test raises must not be pending for any other reason
// while it runs, and the system must do nothing about them by itself.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"
#include "stl_config.h"

#ifdef STL_CFG_IRQ_REG

  .option norvc

#define MSTATUS_MIE 0x8
#define MSTATUS_MPIE 0x80
#define MSTATUS_MPP 0x1800

// Registers with a fixed job, besides a0, a1 and a4 of the signature:
//   a2  address of the register that raises interrupts
//   a3  the interrupt a step is about
//   a5  scratch; the vector number on the way into the handler
//   a6  the interrupts that are raised at the moment
//   a7  how often the handler has run
//   t3  where the next interrupt is expected; 0 if that cannot be told
//   t5  scratch of the handler
//   t6, t0, t1  scratch of the handler of the non-maskable interrupt

// Raise the interrupts in a6 and wait until the core shows them pending.
.macro RAISE
  sw   a6, 0(a2)
771:
  csrr a4, mip
  and  a4, a4, a6
  bne  a4, a6, 771b
.endm

// Lower all interrupts and wait until none of the test's own is pending.
.macro LOWER
  li   a6, 0
  sw   a6, 0(a2)
  li   a5, STL_CFG_IRQ_MASK
771:
  csrr a4, mip
  and  a4, a4, a5
  bnez a4, 771b
.endm

// Open the interrupt enable for exactly one instruction boundary: whatever
// is pending and enabled is taken at the instruction after csrsi.
.macro TAKE
  la   t3, 772f
  csrsi mstatus, MSTATUS_MIE
772:
  csrci mstatus, MSTATUS_MIE
.endm

.macro FOLD_COUNT
  SIG_ACC a0, a7, a1
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_irq_save:
  .space 4 * 6

  .section .text

  // Ibex takes interrupt n at mtvec + 4n, and mtvec is a multiple of 256.
  // Each entry goes to a stub that says which entry it was.
  .balign 256
stl_irq_vectors:
  .set stl_irq_n, 0
  .rept 32
  j    stl_irq_stubs + 8 * stl_irq_n
  .set stl_irq_n, stl_irq_n + 1
  .endr

stl_irq_stubs:
  .set stl_irq_n, 0
  .rept 32
  li   a5, stl_irq_n
#ifdef STL_CFG_IRQ_NMI
  .if stl_irq_n == 31
  j    stl_irq_nmi
  .else
  j    stl_irq_handler
  .endif
#else
  j    stl_irq_handler
#endif
  .set stl_irq_n, stl_irq_n + 1
  .endr

#ifdef STL_CFG_IRQ_NMI
// The non-maskable interrupt. Until its mret the core holds aside what mepc,
// mcause and the stacked part of mstatus were before, and the three
// registers are written like at any other time: zeros and ones go in and
// come out, with nothing of the values held aside in them.
stl_irq_nmi:
  csrr t5, mepc
  csrr t6, mcause
  csrr t0, mstatus
  li   t1, -1
  .irp csr, mepc, mcause
  csrw \csr, zero
  csrr a4, \csr
  SIG_ACC a0, a4, a1
  csrw \csr, t1
  csrr a4, \csr
  SIG_ACC a0, a4, a1
  .endr
  li   t1, MSTATUS_MPIE | MSTATUS_MPP
  csrc mstatus, t1
  csrr a4, mstatus
  SIG_ACC a0, a4, a1
  csrs mstatus, t1
  csrr a4, mstatus
  SIG_ACC a0, a4, a1
  csrw mstatus, t0
  csrw mcause, t6
  csrw mepc, t5
  j    stl_irq_handler
#endif

stl_irq_handler:
  SIG_ACC a0, a5, a1               // the vector
  csrr a4, mcause
  SIG_ACC a0, a4, a1
  beqz t3, 1f
  csrr a4, mepc
  sub  a4, a4, t3                  // 0: taken where it was expected
  SIG_ACC a0, a4, a1
1:
  csrr a4, mstatus
  SIG_ACC a0, a4, a1
  csrr a4, mip
  and  a4, a4, a6                  // everything raised is pending
  SIG_ACC a0, a4, a1
  // Lower the interrupt that was taken, and wait until it is gone.
  csrr a5, mcause
  li   t5, 1
  sll  t5, t5, a5                  // the shift takes the low five bits: the number
  not  a4, t5
  and  a6, a6, a4
  sw   a6, 0(a2)
2:
  csrr a4, mip
  and  a4, a4, t5
  bnez a4, 2b
  addi a7, a7, 1
  li   t5, MSTATUS_MPP
  csrs mstatus, t5                 // return to machine mode, wherever it came from
  mret

  .globl stl_irq
  .type stl_irq, @function
stl_irq:
  STL_ENTER STL_ID_IRQ

  li   a0, 0                       // signature
  li   a7, 0

  la   a2, stl_irq_save
  // The caller's mstatus is put aside whole: the test folds mstatus into
  // its signature, so it starts from a value of its own, with interrupts off.
  li   a5, MSTATUS_MPIE
  csrrw a5, mstatus, a5
  sw   a5, 0(a2)
  csrrw a5, mie, zero
  sw   a5, 4(a2)
  csrr a5, mepc
  sw   a5, 8(a2)
  csrr a5, mcause
  sw   a5, 12(a2)
  csrr a5, mtval
  sw   a5, 16(a2)
  la   a5, stl_irq_vectors
  csrrw a5, mtvec, a5
  sw   a5, 20(a2)
  li   a2, STL_CFG_IRQ_REG
  LOWER

  // ---------------------------------------------------------------------
  // 1. Each interrupt alone
  // ---------------------------------------------------------------------
  li   t4, 1
10:
  li   a5, STL_CFG_IRQ_MASK
  and  a3, t4, a5
  beqz a3, 11f
  csrw mie, a3
  addi a6, a3, 0
  RAISE
  addi zero, zero, 0               // pending and enabled, but mstatus holds it off
  addi zero, zero, 0
  TAKE
11:
  slli t4, t4, 1
  bnez t4, 10b
  FOLD_COUNT

  // ---------------------------------------------------------------------
  // 2. All pending, none enabled
  // ---------------------------------------------------------------------
  csrw mie, zero
  li   a6, STL_CFG_IRQ_MASK
  RAISE
  TAKE
  FOLD_COUNT

  // ---------------------------------------------------------------------
  // 3. All pending, all enabled: in the order of their priority
  // ---------------------------------------------------------------------
  csrw mie, a6
  TAKE
  FOLD_COUNT

  // ---------------------------------------------------------------------
  // 4. All pending, one enabled
  // ---------------------------------------------------------------------
  li   t4, 1
40:
  li   a5, STL_CFG_IRQ_MASK
  and  a3, t4, a5
  beqz a3, 41f
  csrw mie, zero
  li   a6, STL_CFG_IRQ_MASK
  RAISE
  csrw mie, a3
  TAKE
41:
  slli t4, t4, 3                   // every third one will do
  bnez t4, 40b
  FOLD_COUNT
  csrw mie, zero
  LOWER

  // ---------------------------------------------------------------------
  // 5. User mode: taken although mstatus has interrupts off
  // ---------------------------------------------------------------------
  li   a3, (STL_CFG_IRQ_MASK & -STL_CFG_IRQ_MASK)   // the lowest one there is
  csrw mie, a3
  addi a6, a3, 0
  RAISE
  la   t3, 50f
  csrw mepc, t3
  li   a5, MSTATUS_MPP | MSTATUS_MPIE
  csrc mstatus, a5
  mret                             // to user mode ...
50:
  FOLD_COUNT                       // ... and the handler came back in machine mode
  csrr a4, mstatus
  SIG_ACC a0, a4, a1

  // ---------------------------------------------------------------------
  // 6. wfi
  // ---------------------------------------------------------------------
  // Nothing is pending: sleep until the interrupt comes. It is not taken,
  // mstatus has interrupts off; wfi just goes on.
  li   a5, STL_CFG_IRQ_LATER_REG
  addi a6, a3, 0
  sw   a6, 0(a5)
  wfi
  csrr a4, mip
  and  a4, a4, a3                  // pending now: it did sleep
  SIG_ACC a0, a4, a1
  // Pending already: does not sleep.
  wfi
  FOLD_COUNT
  // Pending but not enabled does not wake it; the enabled one that comes
  // later does.
  csrw mie, zero
  LOWER
  li   a6, STL_CFG_IRQ_MASK
  xor  a6, a6, a3                  // all but the one that is enabled below
  RAISE
  csrw mie, a3
  li   a5, STL_CFG_IRQ_LATER_REG
  li   a6, STL_CFG_IRQ_MASK
  sw   a6, 0(a5)
  wfi
  csrr a4, mip
  and  a4, a4, a3
  SIG_ACC a0, a4, a1
  csrw mie, zero
  LOWER

#ifdef STL_CFG_IRQ_NMI
  // ---------------------------------------------------------------------
  // 7. The non-maskable interrupt
  //
  // It is taken with interrupts off, and its return puts mepc, mcause and
  // the stacked part of mstatus back to what they were before it.
  // ---------------------------------------------------------------------
.macro NMI epc, cause, status_set, status_clear
  li   a5, \epc
  csrw mepc, a5
  li   a5, \cause
  csrw mcause, a5
  li   a5, \status_set
  csrs mstatus, a5
  li   a5, \status_clear
  csrc mstatus, a5
  li   t3, 0                       // it comes when it comes
  addi t4, a7, 0
  li   a6, 1 << 31
  sw   a6, 0(a2)
771:
  beq  a7, t4, 771b                // until the handler has run
  csrr a4, mepc
  SIG_ACC a0, a4, a1
  csrr a4, mcause
  SIG_ACC a0, a4, a1
  csrr a4, mstatus
  SIG_ACC a0, a4, a1
.endm
  NMI 0x5555aaaa, 0x0000000a, MSTATUS_MPIE | MSTATUS_MPP, 0
  NMI 0xaaaa5554, 0x80000015, 0, MSTATUS_MPIE | MSTATUS_MPP
  FOLD_COUNT
#endif

  la   a2, stl_irq_save
  lw   a5, 20(a2)
  csrw mtvec, a5
  lw   a5, 16(a2)
  csrw mtval, a5
  lw   a5, 12(a2)
  csrw mcause, a5
  lw   a5, 8(a2)
  csrw mepc, a5
  lw   a5, 4(a2)
  csrw mie, a5
  lw   a5, 0(a2)
  csrw mstatus, a5

  STL_RETURN STL_ID_IRQ, STL_EXPECTED_IRQ
  .size stl_irq, . - stl_irq

#endif  // STL_CFG_IRQ_REG
