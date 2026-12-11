// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// ALU test.
//
//   uint32_t stl_alu(void);   STL_PASS, or what differs in the signature
//
// Every register-register operation of the ALU and every branch comparison is
// run over pairs of operands from a table of corner values and walking bits.
// Each value is paired with PAIRS others, a different set for each value, so
// that the carry chain, the shifter and the comparator see long and short
// propagations without running the full square of the table.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"

  .option norvc

#define PAIRS  8
#define STRIDE 11   // table entries between partners; no common factor with the table size

// Fold "branch taken" bits for the six comparisons of a2 with a3 into a4.
.macro BRANCH_BIT insn, bit
  \insn a2, a3, 1f
  ori  a4, a4, \bit
1:
.endm

  .section .rodata
  .balign 4
alu_operands:
  .word 0x00000000, 0x00000001, 0xffffffff, 0x7fffffff, 0x80000000
  .word 0x55555555, 0xaaaaaaaa, 0x33333333, 0xcccccccc
  .word 0x0f0f0f0f, 0xf0f0f0f0, 0x00ff00ff, 0xff00ff00
  .word 0x0000ffff, 0xffff0000, 0x12345678, 0xfedcba98
  // walking one
  .word 0x00000002, 0x00000004, 0x00000008, 0x00000010, 0x00000020, 0x00000040, 0x00000080
  .word 0x00000100, 0x00000200, 0x00000400, 0x00000800, 0x00001000, 0x00002000, 0x00004000
  .word 0x00008000, 0x00010000, 0x00020000, 0x00040000, 0x00080000, 0x00100000, 0x00200000
  .word 0x00400000, 0x00800000, 0x01000000, 0x02000000, 0x04000000, 0x08000000, 0x10000000
  .word 0x20000000, 0x40000000
  // walking zero
  .word 0xfffffffe, 0xfffffffd, 0xfffffffb, 0xfffffff7, 0xffffffef, 0xffffffdf, 0xffffffbf
  .word 0xffffff7f, 0xfffffeff, 0xfffffdff, 0xfffffbff, 0xfffff7ff, 0xffffefff, 0xffffdfff
  .word 0xffffbfff, 0xffff7fff, 0xfffeffff, 0xfffdffff, 0xfffbffff, 0xfff7ffff, 0xffefffff
  .word 0xffdfffff, 0xffbfffff, 0xff7fffff, 0xfeffffff, 0xfdffffff, 0xfbffffff, 0xf7ffffff
  .word 0xefffffff, 0xdfffffff, 0xbfffffff
alu_operands_end:

  .section .text
  .globl stl_alu
  .type stl_alu, @function
stl_alu:
  STL_ENTER STL_ID_ALU

  li   a0, 0                      // signature
  la   a5, alu_operands           // first operand
  la   a7, alu_operands_end
  la   t2, alu_operands
  sub  t3, a7, t2                 // table size in bytes

outer:
  lw   a2, 0(a5)
  addi t0, a5, 4                  // second operand: starts one entry further on
  li   a6, PAIRS

inner:
  bltu t0, a7, 2f                 // wrap around the end of the table
  sub  t0, t0, t3
2:
  lw   a3, 0(t0)

  add  a4, a2, a3
  SIG_ACC a0, a4, a1
  sub  a4, a2, a3
  SIG_ACC a0, a4, a1
  and  a4, a2, a3
  SIG_ACC a0, a4, a1
  or   a4, a2, a3
  SIG_ACC a0, a4, a1
  xor  a4, a2, a3
  SIG_ACC a0, a4, a1
  sll  a4, a2, a3
  SIG_ACC a0, a4, a1
  srl  a4, a2, a3
  SIG_ACC a0, a4, a1
  sra  a4, a2, a3
  SIG_ACC a0, a4, a1
  slt  a4, a2, a3
  SIG_ACC a0, a4, a1
  sltu a4, a2, a3
  SIG_ACC a0, a4, a1

  li   a4, 0
  BRANCH_BIT beq,  0x01
  BRANCH_BIT bne,  0x02
  BRANCH_BIT blt,  0x04
  BRANCH_BIT bge,  0x08
  BRANCH_BIT bltu, 0x10
  BRANCH_BIT bgeu, 0x20
  SIG_ACC a0, a4, a1

  addi t0, t0, 4 * STRIDE
  addi a6, a6, -1
  bnez a6, inner

  addi a5, a5, 4
  bltu a5, a7, outer

  // Immediate forms: the same ALU, operands taken from the instruction.
  li   a2, 0x5a5a5a5a
  addi a4, a2, 0x7ff
  SIG_ACC a0, a4, a1
  addi a4, a2, -0x800
  SIG_ACC a0, a4, a1
  andi a4, a2, 0x555
  SIG_ACC a0, a4, a1
  andi a4, a2, -0x556
  SIG_ACC a0, a4, a1
  ori  a4, a2, 0x555
  SIG_ACC a0, a4, a1
  ori  a4, a2, -0x556
  SIG_ACC a0, a4, a1
  xori a4, a2, 0x555
  SIG_ACC a0, a4, a1
  xori a4, a2, -0x556
  SIG_ACC a0, a4, a1
  slti a4, a2, 0x7ff
  SIG_ACC a0, a4, a1
  slti a4, a2, -0x800
  SIG_ACC a0, a4, a1
  sltiu a4, a2, 0x7ff
  SIG_ACC a0, a4, a1
  sltiu a4, a2, -0x800
  SIG_ACC a0, a4, a1
  slli a4, a2, 1
  SIG_ACC a0, a4, a1
  slli a4, a2, 31
  SIG_ACC a0, a4, a1
  srli a4, a2, 1
  SIG_ACC a0, a4, a1
  srli a4, a2, 31
  SIG_ACC a0, a4, a1
  li   a2, 0xa5a5a5a5
  srai a4, a2, 1
  SIG_ACC a0, a4, a1
  srai a4, a2, 31
  SIG_ACC a0, a4, a1
  lui  a4, 0xaaaaa
  SIG_ACC a0, a4, a1
  lui  a4, 0x55555
  SIG_ACC a0, a4, a1
  STL_RETURN STL_ID_ALU, STL_EXPECTED_ALU
  .size stl_alu, . - stl_alu
