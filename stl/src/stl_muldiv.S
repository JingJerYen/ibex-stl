// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Multiplier and divider test.
//
//   uint32_t stl_muldiv_<n>(void);   STL_PASS, or what differs in the signature
//
//   0 to 5   multiplications, each part with 13 of the 78 first operands
//   6 to 8   divisions, each part with 7 of the 21 dividends
//   9        the divisions the standard defines by hand
//   10, 11   divisions with a walking one, each part with 16 of its places
//
// The four multiplications run over pairs from the operand table the ALU test
// uses: corner values, a walking one and a walking zero in either operand.
//
// A division takes some forty cycles, so the four divisions get fewer pairs,
// chosen for what the divider is made of: a walking one as dividend and as
// divisor for the shift registers, all-ones and alternating dividends for the
// subtractor, and the cases the standard defines by hand: division by zero
// and the one signed overflow.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"
#include "stl_operands.inc"

  .option norvc

// A stride is the number of table entries between one partner and the next.
// A table of n entries gives n / gcd(n, stride) different partners; pairs
// beyond that would repeat the first ones. The multiplications have 78
// entries to choose from, the divisions 21 / 7 = 3, a third of the table
// apart: more of them were tried and detected nothing more.
#define MUL_FIRSTS 13   // entries that a part takes as first operand
#define MUL_PAIRS  6
#define MUL_STRIDE 11
#define DIV_FIRSTS 7
#define DIV_PAIRS  3
#define DIV_STRIDE 7

.macro MUL_OPS
  mul    a4, a2, a3
  SIG_ACC a0, a4, a1
  mulh   a4, a2, a3
  SIG_ACC a0, a4, a1
  mulhsu a4, a2, a3
  SIG_ACC a0, a4, a1
  mulhu  a4, a2, a3
  SIG_ACC a0, a4, a1
.endm

.macro DIV_OPS
  div    a4, a2, a3
  SIG_ACC a0, a4, a1
  divu   a4, a2, a3
  SIG_ACC a0, a4, a1
  rem    a4, a2, a3
  SIG_ACC a0, a4, a1
  remu   a4, a2, a3
  SIG_ACC a0, a4, a1
.endm

// Run `ops` with a2 = `firsts` entries of a table, from a5 on, and a3 =
// `pairs` other entries for each, `stride` entries apart. Leaves the signature
// in a0. Returns to t4.
.macro PAIR_LOOP table, table_end, firsts, pairs, stride, ops
  li   a0, 0                      // signature
  la   a7, \table_end
  la   t3, \table
  sub  t3, a7, t3                 // table size in bytes
  li   t5, \firsts
10:
  lw   a2, 0(a5)
  addi t0, a5, 4                  // second operand: starts one entry further on
  li   a6, \pairs
11:
  bltu t0, a7, 12f                // wrap around the end of the table
  sub  t0, t0, t3
12:
  lw   a3, 0(t0)
  \ops
  addi t0, t0, 4 * \stride
  addi a6, a6, -1
  bnez a6, 11b
  addi a5, a5, 4
  addi t5, t5, -1
  bnez t5, 10b
  jr   t4
.endm

  .section .rodata
  .balign 4
mul_operands:
  STL_OPERAND_TABLE
mul_operands_end:

div_operands:
  .word 0x00000000, 0x00000001, 0xffffffff, 0x7fffffff, 0x80000000
  .word 0x55555555, 0xaaaaaaaa, 0x33333333, 0xcccccccc
  .word 0x0000ffff, 0xffff0000, 0x12345678, 0xfedcba98
  .word 0x00000003, 0x00000007, 0xfffffffd, 0x00010001, 0x000000ff
  .word 0x80000001, 0x7ffffffe, 0x00000010
div_operands_end:

// Pairs that have to be there whatever the loop above happens to pick.
div_special:
  .word 0x00000000, 0x00000000    // 0 / 0
  .word 0x12345678, 0x00000000    // x / 0
  .word 0xfedcba98, 0x00000000    // -x / 0
  .word 0x80000000, 0xffffffff    // the signed overflow
  .word 0x80000000, 0x00000001
  .word 0x80000000, 0x80000000
  .word 0x7fffffff, 0xffffffff
  .word 0xffffffff, 0xffffffff
  .word 0xffffffff, 0x00000001
  .word 0x00000001, 0xffffffff
  .word 0x00000001, 0x80000000
  .word 0xaaaaaaaa, 0x55555555
  .word 0x55555555, 0xaaaaaaaa
div_special_end:

  .section .text

stl_muldiv_mul_pairs:
  PAIR_LOOP mul_operands, mul_operands_end, MUL_FIRSTS, MUL_PAIRS, MUL_STRIDE, MUL_OPS

stl_muldiv_div_pairs:
  PAIR_LOOP div_operands, div_operands_end, DIV_FIRSTS, DIV_PAIRS, DIV_STRIDE, DIV_OPS

#define MUL_PART(n, i)                          \
  STL_PART_BEGIN(MULDIV, muldiv, n);            \
  la   a5, mul_operands + 4 * MUL_FIRSTS * i;   \
  jal  t4, stl_muldiv_mul_pairs;                \
  STL_PART_END(MULDIV, muldiv, n)

#define DIV_PART(n, i)                          \
  STL_PART_BEGIN(MULDIV, muldiv, n);            \
  la   a5, div_operands + 4 * DIV_FIRSTS * i;   \
  jal  t4, stl_muldiv_div_pairs;                \
  STL_PART_END(MULDIV, muldiv, n)

MUL_PART(0, 0)
MUL_PART(1, 1)
MUL_PART(2, 2)
MUL_PART(3, 3)
MUL_PART(4, 4)
MUL_PART(5, 5)

DIV_PART(6, 0)
DIV_PART(7, 1)
DIV_PART(8, 2)

STL_PART_BEGIN(MULDIV, muldiv, 9)
  li   a0, 0                      // signature
  la   a5, div_special
  la   a7, div_special_end
20:
  lw   a2, 0(a5)
  lw   a3, 4(a5)
  DIV_OPS
  addi a5, a5, 8
  bltu a5, a7, 20b

STL_PART_END(MULDIV, muldiv, 9)

// A walking one through the divider: as the dividend, as the divisor, and as
// both, which leaves it in the quotient or in the remainder. a5 = its first
// place; it takes 16. Leaves the signature in a0. Returns to t4.
stl_muldiv_walk:
  li   a0, 0                      // signature
  li   t5, 16
30:
  not  t0, a5
  addi a2, a5, 0
  li   a3, 1
  divu a4, a2, a3                 // 2^i / 1: quotient 2^i
  SIG_ACC a0, a4, a1
  addi a2, t0, 0
  addi a3, a5, 0
  divu a4, a2, a3                 // ~2^i / 2^i
  SIG_ACC a0, a4, a1
  remu a4, a2, a3
  SIG_ACC a0, a4, a1
  addi a2, a5, 0
  addi a3, t0, 0
  remu a4, a2, a3                 // 2^i % ~2^i: remainder 2^i, except at the top
  SIG_ACC a0, a4, a1
  div  a4, a2, a3                 // 2^i / ~2^i, signed
  SIG_ACC a0, a4, a1
  rem  a4, a3, a2                 // ~2^i % 2^i, signed
  SIG_ACC a0, a4, a1
  slli a5, a5, 1
  addi t5, t5, -1
  bnez t5, 30b
  jr   t4

STL_PART_BEGIN(MULDIV, muldiv, 10)
  li   a5, 1
  jal  t4, stl_muldiv_walk
STL_PART_END(MULDIV, muldiv, 10)

STL_PART_BEGIN(MULDIV, muldiv, 11)
  li   a5, 1 << 16
  jal  t4, stl_muldiv_walk
STL_PART_END(MULDIV, muldiv, 11)
