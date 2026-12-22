// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// ALU test.
//
//   uint32_t stl_alu_<n>(void);   STL_PASS, or what differs in the signature
//
//   0, 1  pairs of operands, each part with six first operands
//   2     operands from the instruction, and the 16-bit forms
//
// Every register-register operation of the ALU and every branch comparison is
// run over pairs of operands from a table of corner values and walking bits.
// The first operand is one of the first twelve entries: zeros, ones, the ends
// of the range and alternating patterns. Each of them is paired with PAIRS
// others, a different set for each, and together these are the whole table: a
// walking one and a walking zero as second operand. The carry chain, the
// shifter and the comparator see long and short propagations that way. With
// the rest of the table as first operand too, the test takes six times as long
// and detects hardly anything more: doc/library.md.
//
// The last part has the forms that take an operand from the instruction, and
// then the 16-bit forms of all of them. Those add nothing to the ALU: they are for the
// decoder that turns a 16-bit instruction into its 32-bit one, and they have
// every bit of an immediate and of a register number at 0 and at 1.
//
// Only caller-saved registers are used, so nothing needs saving. Two of the
// 16-bit instructions work on the stack pointer, and one of them changes it:
// it is put back after the next instruction.

#include "stl_asm.h"
#include "stl_operands.inc"

  .option norvc

#define PAIRS  8
#define STRIDE 11   // table entries between partners; no common factor with the table size
#define FIRSTS 6    // table entries that a part takes as first operand

// Fold "branch taken" bits for the six comparisons of a2 with a3 into a4.
.macro BRANCH_BIT insn, bit
  \insn a2, a3, 1f
  ori  a4, a4, \bit
1:
.endm

// One 16-bit instruction, then fold the register it wrote.
.macro C_OP reg, insn:vararg
  .option push
  .option rvc
  \insn
  .option pop
  SIG_ACC a0, \reg, a1
.endm

// The same for an instruction that writes a1, which SIG_ACC needs for itself.
.macro C_OP_A1 insn:vararg
  .option push
  .option rvc
  \insn
  .option pop
  addi a4, a1, 0
  SIG_ACC a0, a4, a1
.endm

  .section .rodata
  .balign 4
alu_operands:
  STL_OPERAND_TABLE
alu_operands_end:

  .section .text

// FIRSTS entries of the table, from a5 on, each with all its partners.
// Leaves the signature in a0. Returns to t4.
stl_alu_pairs:
  li   a0, 0                      // signature
  la   a7, alu_operands_end
  la   t2, alu_operands
  sub  t3, a7, t2                 // table size in bytes
  li   t5, FIRSTS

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
  addi t5, t5, -1
  bnez t5, outer
  jr   t4

#define PAIRS_PART(n)                       \
  STL_PART_BEGIN(ALU, alu, n);              \
  la   a5, alu_operands + 4 * FIRSTS * n;   \
  jal  t4, stl_alu_pairs;                   \
  STL_PART_END(ALU, alu, n)

PAIRS_PART(0)
PAIRS_PART(1)

STL_PART_BEGIN(ALU, alu, 2)
  li   a0, 0                      // signature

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

  // ---------------------------------------------------------------------
  // 16-bit forms
  //
  // An instruction of 16 bits moves what follows by half a word, so the
  // 32-bit instructions in between are in two words half of the time.
  // ---------------------------------------------------------------------

  // A register of any number and a 6-bit immediate: 21 and -22 are 010101
  // and 101010.
  li   t0, 0x12345678
  C_OP t0, c.addi t0, 21
  li   a2, 0x12345678
  C_OP a2, c.addi a2, -22
  li   t6, 0x7fffffff
  C_OP t6, c.addi t6, 1
  li   a6, 0x80000000
  C_OP a6, c.addi a6, -1

  C_OP a3, c.li a3, 21
  C_OP t4, c.li t4, -22
  C_OP t1, c.li t1, 31
  C_OP a7, c.li a7, -32

  C_OP a4, c.lui a4, 0x15
  C_OP t5, c.lui t5, 0xfffea
  C_OP t2, c.lui t2, 0x1f
  C_OP a5, c.lui a5, 0xfffe0

  li   t0, 0x5a5a5a5b
  C_OP t0, c.slli t0, 21
  li   a3, 0x5a5a5a5b
  C_OP a3, c.slli a3, 10
  li   t3, 0xa5a5a5a5
  C_OP t3, c.slli t3, 31
  li   a6, 0xa5a5a5a5
  C_OP a6, c.slli a6, 1

  // Registers x8 to x15 only, in a field of three bits. a1 to a5 have each
  // of those bits at 0 and at 1.
  li   a2, 0xa5a5a5a5
  C_OP a2, c.srli a2, 21
  li   a1, 0xa5a5a5a5
  C_OP_A1 c.srli a1, 10
  li   a3, 0xa5a5a5a5
  C_OP a3, c.srai a3, 21
  li   a4, 0x5a5a5a5a
  C_OP a4, c.srai a4, 10
  li   a1, 0x87654321
  C_OP_A1 c.srai a1, 1
  li   a5, 0xffffffff
  C_OP a5, c.andi a5, 21
  li   a1, 0xffffffff
  C_OP_A1 c.andi a1, -22

  li   a2, 0x80000000
  li   a3, 0x00000001
  C_OP a2, c.sub a2, a3            // a borrow through every bit
  li   a5, 0x12345678
  li   a1, 0xfedcba98
  C_OP a5, c.sub a5, a1
  li   a4, 0x0f0f3355
  li   a2, 0x55aa0ff0
  C_OP a4, c.xor a4, a2
  li   a1, 0x0f0f3355
  li   a5, 0x55aa0ff0
  C_OP_A1 c.xor a1, a5
  li   a3, 0x0f0f3355
  li   a4, 0x55aa0ff0
  C_OP a3, c.or a3, a4
  li   a2, 0x0f0f3355
  li   a1, 0x55aa0ff0
  C_OP a2, c.or a2, a1
  li   a5, 0x0f0f3355
  li   a3, 0x55aa0ff0
  C_OP a5, c.and a5, a3
  li   a1, 0x0f0f3355
  li   a4, 0x55aa0ff0
  C_OP_A1 c.and a1, a4

  // Two registers of any number.
  li   a2, 0x13579bdf
  C_OP t1, c.mv t1, a2
  li   t6, 0x2468ace0
  C_OP a5, c.mv a5, t6
  li   t0, 0xfdb97531
  C_OP a6, c.mv a6, t0
  li   t2, 0x7fffffff
  li   a3, 0x00000001
  C_OP t2, c.add t2, a3            // a carry through every bit
  li   a2, 0x12345678
  li   t3, 0xfedcba98
  C_OP a2, c.add a2, t3
  li   t4, 0x55555555
  li   a7, 0x2aaaaaaa
  C_OP t4, c.add t4, a7

  // The two that work on the stack pointer. Its value is the caller's and
  // must not get into the signature: what the instruction added to it does.
  // 0x154 and 0x2a8 are 01010101 and 10101010 in the bits there are.
  .option push
  .option rvc
  c.addi4spn a2, sp, 0x154
  .option pop
  sub  a4, a2, sp
  SIG_ACC a0, a4, a1
  .option push
  .option rvc
  c.addi4spn a5, sp, 0x2a8
  .option pop
  sub  a4, a5, sp
  SIG_ACC a0, a4, a1
  .option push
  .option rvc
  c.addi4spn a1, sp, 4
  .option pop
  sub  a4, a1, sp
  SIG_ACC a0, a4, a1

  // 336 and -352 are 010101 and 101010 in the bits there are.
  addi t0, sp, 0
  .option push
  .option rvc
  c.addi16sp sp, 336
  .option pop
  sub  a4, sp, t0
  addi sp, t0, 0
  SIG_ACC a0, a4, a1
  .option push
  .option rvc
  c.addi16sp sp, -352
  .option pop
  sub  a4, sp, t0
  addi sp, t0, 0
  SIG_ACC a0, a4, a1

STL_PART_END(ALU, alu, 2)
