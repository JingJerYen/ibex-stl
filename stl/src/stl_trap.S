// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Exception test.
//
//   uint32_t stl_trap_<n>(void);   STL_PASS, or what differs in the signature
//
//   0  every exception the core can raise by itself, in machine mode and in
//      user mode
//   1  those of the bus, if the system has an address that answers with an
//      error (stl_config.h): at every byte of that word, and with loads that
//      go on into the word behind it
//
// The test's own handler folds what the core recorded into the signature: the
// cause, the trap value, the status register, and whether the saved address is
// that of the instruction that trapped. Then it returns behind that
// instruction.
//
// For this the test takes over the trap vector. It changes, and puts back
// before it returns: mtvec, mstatus, mie, mepc, mcause, mtval, mcounteren and
// the Ibex register cpuctrlsts. With a PMP (stl_config.h) part 0 also takes
// entry 0 of it: user mode may do nothing that no entry allows. The entry must
// not be locked, nor entry 1 if that takes its lower bound from entry 0, and
// mseccfg must be 0, as after a reset. The PMP itself is tested in stl_pmp.S.
// While the test runs, interrupts are off, part 0 is in user mode for a few
// instructions at a time, and a trap that is not one of the test's own makes
// the test fail.
//
// The test must not be called from a trap handler: its exceptions would be
// exceptions within an exception.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"
#include "stl_config.h"

  .option norvc

// Fold a4 into the signature. The step is a routine of this file, called with
// a7 for the return address: written out at every place it is used, it was
// most of the test's code.
.macro FOLD
  jal  a7, stl_trap_fold
.endm

#define CSR_CPUCTRLSTS 0x7c0

#define MSTATUS_MIE 0x8
#define MSTATUS_MPIE 0x80
#define MSTATUS_MPP 0x1800

// Registers with a fixed job, besides a0, a1 and a4 of the signature:
//   t3  where the next trap is expected
//   t4  where to go on after it
//   a5  scratch, for the handler too
//   t6  base register of two accesses that are refused
//   a2  the block the application's registers are saved in
//   a6  the stack pointer, while another one is in its place

// `insn` traps. Afterwards, fold the status register the handler's mret left.
.macro TRAP insn:vararg
  la   t3, 771f
  la   t4, 772f
771:
  \insn
772:
  csrr a4, mstatus
  FOLD
.endm

// The same with `insn` executed in user mode. The handler returns to machine
// mode whatever mode the trap came from.
.macro TRAP_U insn:vararg
  la   t3, 771f
  la   t4, 772f
  csrw mepc, t3
  li   a5, MSTATUS_MPP
  csrc mstatus, a5
  mret
771:
  \insn
772:
  csrr a4, mstatus
  FOLD
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_trap_save:
  .space 4 * 8
#ifdef STL_CFG_PMP
  .space 4 * 2
#endif

  .section .text

  // Ibex takes an exception at mtvec and interrupt n at mtvec + 4n, and
  // mtvec is a multiple of 256.
  .balign 256
stl_trap_vectors:
  j    stl_trap_exception
  .rept 31
  j    stl_trap_unexpected
  .endr

stl_trap_exception:
  csrr a4, mcause
  FOLD
  csrr a4, mtval
  FOLD
  csrr a4, mepc
  sub  a4, a4, t3                  // 0: the trap is where it was expected
  FOLD
  csrr a4, mstatus
  FOLD
  csrr a4, CSR_CPUCTRLSTS
  FOLD
  csrw mepc, t4
  li   a5, MSTATUS_MPP
  csrs mstatus, a5                 // back to machine mode
  mret

// An interrupt: none is enabled, so only a non-maskable one gets here. The
// test cannot pass after that.
stl_trap_unexpected:
  ori  a0, a0, 1
  slli a0, a0, 1
  mret

// What a part starts with: the application's registers are put aside, and the
// signature is 0. Returns to t0.
stl_trap_begin:
  li   a0, 0                       // signature

  la   a2, stl_trap_save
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
  csrr a5, CSR_CPUCTRLSTS
  sw   a5, 20(a2)
  csrr a5, mcounteren
  sw   a5, 24(a2)
  la   a5, stl_trap_vectors
  csrrw a5, mtvec, a5
  sw   a5, 28(a2)
  li   a5, 0xc0
  csrc CSR_CPUCTRLSTS, a5          // no exception seen yet
  csrw mcounteren, zero
  jr   t0

// And what it ends with. Returns to t0.
stl_trap_end:
  csrr a4, mstatus
  FOLD

  // The test's own mstatus may have interrupts on by now. The caller has them
  // off, and must not get one in the moment mie is back and mstatus is not.
  csrci mstatus, MSTATUS_MIE
  lw   a5, 28(a2)
  csrw mtvec, a5
  lw   a5, 24(a2)
  csrw mcounteren, a5
  lw   a5, 20(a2)
  csrw CSR_CPUCTRLSTS, a5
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
  jr   t0

STL_PART_BEGIN(TRAP, trap, 0)
  jal  t0, stl_trap_begin

  // ---------------------------------------------------------------------
  // Machine mode
  // ---------------------------------------------------------------------
  TRAP ecall
  csrsi mstatus, MSTATUS_MIE       // the next trap has an interrupt enable to stack
  TRAP ebreak
  TRAP .word 0xaaaaaaff            // no such instruction
  csrsi mstatus, MSTATUS_MIE
  TRAP .word 0x5555557f
  csrci mstatus, MSTATUS_MIE
  TRAP .2byte 0x0000, 0x0001       // 16 bits of zeros, and a c.nop to fill the word
  TRAP .2byte 0x9ffd, 0x0001       // a 16-bit instruction that RV32 does not have
  TRAP .2byte 0x9c01, 0x0001
  TRAP .2byte 0x9002, 0x0001       // c.ebreak: a breakpoint like the 32-bit one
  TRAP .word 0x00200073            // uret
  TRAP .word 0x10200073            // sret
  TRAP .word 0x7b200073            // dret, outside debug mode
  TRAP .word 0x00000073 | (1 << 7)     // ecall with a destination register
  TRAP .word 0x00100073 | (1 << 15)    // ebreak with a source register
  TRAP .word 0x30200073 | (31 << 7)    // mret with a destination register
  TRAP .word 0x10500073 | (31 << 15)   // wfi with a source register
  TRAP .word 0x30004073            // a CSR instruction with function code 4
  // registers that do not exist in this configuration
#ifndef STL_CFG_PMP
  TRAP csrr a4, 0x3a0              // pmpcfg0
  TRAP csrr a4, 0x3bf              // pmpaddr15
#endif
  TRAP csrr a4, 0x7a0              // tselect
  TRAP csrr a4, 0x7a1              // tdata1
#ifndef STL_CFG_PMP
  TRAP csrr a4, 0x747              // mseccfg
#endif
  TRAP csrr a4, 0x000
  TRAP csrr a4, 0x5a8              // scontext
  TRAP csrr a4, 0xbc1              // a CHERIoT register
  TRAP csrw 0xfff, a5
  // debug registers, outside debug mode
  TRAP csrr a4, 0x7b0
  TRAP csrr a4, 0x7b1
  TRAP csrw 0x7b2, a5
  TRAP csrw 0x7b3, a5
  // writing a read-only register traps; the forms that do not write do not
  TRAP csrw mvendorid, a5
  TRAP csrrwi a4, marchid, 0
  TRAP csrrs a4, mimpid, a5
  TRAP csrrci a4, mhartid, 1
  TRAP csrw cycle, a5
  csrrs  a4, mvendorid, zero
  FOLD
  csrrc  a4, marchid, zero
  FOLD
  csrrsi a4, mimpid, 0
  FOLD
  csrrci a4, mhartid, 0
  FOLD

  // ---------------------------------------------------------------------
  // User mode
  // ---------------------------------------------------------------------
#ifdef STL_CFG_PMP
  csrr a5, pmpaddr0
  sw   a5, 32(a2)
  csrr a5, pmpcfg0
  sw   a5, 36(a2)
  li   a5, -1                      // the whole address space,
  csrw pmpaddr0, a5
  csrwi pmpcfg0, 0x1f              // to read, write and execute
#endif
  TRAP_U ecall
  csrsi mstatus, MSTATUS_MIE
  TRAP_U ebreak
  csrci mstatus, MSTATUS_MIE
  TRAP_U mret
  TRAP_U csrr a4, mstatus
  TRAP_U csrr a4, mscratch
  TRAP_U csrw mepc, a5
  TRAP_U csrr a4, mvendorid
  TRAP_U csrr a4, cycle            // mcounteren is 0
  TRAP_U csrr a4, instreth
  TRAP_U .word 0xaaaaaaff
  li   a5, 1 << 21                 // mstatus.TW: wfi traps in user mode
  csrs mstatus, a5
  TRAP_U wfi
  li   a5, 1 << 21
  csrc mstatus, a5
  // What user mode may do goes on as usual, up to the ecall.
  la   t4, 2f
  la   a5, 1f
  csrw mepc, a5
  li   a5, MSTATUS_MPP
  csrc mstatus, a5
  li   a3, 0x12345678
  mret
1:
  xori a4, a3, -1
  FOLD
  la   t3, 3f
3:
  ecall
2:
#ifdef STL_CFG_PMP
  lw   a5, 36(a2)
  csrw pmpcfg0, a5
  lw   a5, 32(a2)
  csrw pmpaddr0, a5
#endif

  jal  t0, stl_trap_end
STL_PART_END(TRAP, trap, 0)

#ifdef STL_CFG_BUS_ERROR_ADDR_0
// ---------------------------------------------------------------------
// Bus errors
// ---------------------------------------------------------------------
.macro BUS_ERRORS addr
  li   a3, \addr
  TRAP lw  a4, 0(a3)
  TRAP lh  a4, 0(a3)
  TRAP lbu a4, 0(a3)
  csrsi mstatus, MSTATUS_MIE
  TRAP sw  a3, 0(a3)
  TRAP sh  a3, 0(a3)
  TRAP sb  a3, 0(a3)
  csrci mstatus, MSTATUS_MIE
  // the other bytes of the word: the trap value has the two low bits
  TRAP lbu a4, 1(a3)
  TRAP lb  a4, 3(a3)
  TRAP lhu a4, 2(a3)
  TRAP sb  a3, 2(a3)
  TRAP sh  a3, 1(a3)
  // loads that go on into the next word: the first half is refused
  TRAP lw  a4, 1(a3)
  TRAP lw  a4, 3(a3)
  TRAP lh  a4, 3(a3)
  // A trap without a trap value, right behind one with an address: nothing
  // of the address is left in it.
  TRAP ecall
  // And the other way round. These two instructions are ones nearly
  // throughout, and nothing of them shows in the address that is recorded.
  addi t6, a3, 1
  TRAP lbu t6, -1(t6)
  TRAP sb  t6, -1(t6)
  TRAP ecall
#ifdef STL_CFG_ZCMP
  // cm.push and cm.pop, whose first access is refused: nothing of the rest is
  // done, and the next one starts at its beginning.
  addi a6, sp, 0
  addi sp, a3, 4
  TRAP .2byte 0xb852, 0x0001       // cm.push {ra, s0}, -16
  TRAP .2byte 0xb8f2, 0x0001       // cm.push {ra, s0-s11}, -64
  addi sp, a3, -12
  TRAP .2byte 0xba52, 0x0001       // cm.pop {ra, s0}, 16
  TRAP .2byte 0xbe62, 0x0001       // cm.popret {ra, s0-s1}, 16
  sub  a4, sp, a3
  FOLD
  addi sp, a6, 0
#endif
  // an instruction fetch: the trap is at the address itself
  li   t3, \addr
  la   t4, 772f
  jr   t3
772:
  // and the same by returning from a trap to that address
  la   t4, 773f
  csrw mepc, t3
  li   a5, MSTATUS_MPP
  csrs mstatus, a5
  mret
773:
.endm

STL_PART_BEGIN(TRAP, trap, 1)
  jal  t0, stl_trap_begin
  BUS_ERRORS STL_CFG_BUS_ERROR_ADDR_0
  BUS_ERRORS STL_CFG_BUS_ERROR_ADDR_1
  jal  t0, stl_trap_end
STL_PART_END(TRAP, trap, 1)
#endif

  .section .text
  .balign 4
stl_trap_fold:
  SIG_ACC a0, a4, a1
  jr   a7
