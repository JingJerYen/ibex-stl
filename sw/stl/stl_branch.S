// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Jump and branch test.
//
//   uint32_t stl_branch(void);   STL_PASS, or what differs in the signature
//
// The comparisons behind the conditional branches belong to the ALU test.
// This one is about where the program goes and what a jump leaves behind:
//   1. jal and jalr, forwards and backwards, and the return address each one
//      writes. jalr with offsets that have every bit of the immediate at 0
//      and at 1, with a target whose lowest bit is set, and with the same
//      register for base and link.
//   2. Every conditional branch taken and not taken, forwards and backwards.
//   3. The 16-bit jumps and branches, and 32-bit instructions that start in
//      the middle of a word, as targets and as jumps and branches themselves.
//   4. A jump to a piece of code in a section of its own, .stl_far, a jal
//      and a branch there, and a jump back. Where the linker puts the section
//      is up to the system: the further from the rest of the library, the
//      more bits of the program counter the test reaches. The jumps there and
//      back are jalr, which reaches any address, and anywhere will do for the
//      test to pass. The high bits of a jump offset need no distance: they
//      are all 0 in a short jump forwards and all 1 in one backwards.
//
// The signature gets a number for every place the program passes, in the
// order it passes them, and for every return address its difference to the
// address it should be: no address goes in as it is.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"

  .option norvc

// Registers with a fixed job, besides a0, a1 and a4 of the signature:
//   a5  scratch
//   t3  the return address the next far jump should leave
//   t6  the caller's return address

// The program came by here.
.macro MARK n
  li   a4, \n
  SIG_ACC a0, a4, a1
.endm

// `reg` should hold the address of `label`.
.macro CHECK_LINK reg, label
  la   a5, \label
  sub  a4, \reg, a5
  SIG_ACC a0, a4, a1
.endm

// A far jump arrived: its return address should be t3.
.macro ARRIVE n
  sub  a4, ra, t3
  SIG_ACC a0, a4, a1
  MARK \n
.endm

// Go to `target`, however far it is, leaving the return address in ra.
.macro FAR_JUMP target
  la   t3, 771f
  la   a5, \target
  jalr ra, 0(a5)
771:
.endm

// A conditional branch with operands that make it be taken and not be taken.
.macro BRANCH insn, taken_a, taken_b, not_a, not_b, n
  \insn \not_a, \not_b, 771f       // not taken
  MARK \n
  \insn \taken_a, \taken_b, 772f   // taken, forwards
771:
  MARK \n + 0x100                  // never
  j    773f
774:
  MARK \n + 0x200
  j    773f
772:
  MARK \n + 0x300
  \insn \taken_a, \taken_b, 774b   // taken, backwards
  MARK \n + 0x400                  // never
773:
.endm

// A jump and a branch from here have the far address as the one they add
// their offset to.
  .section .stl_far, "ax"
  .balign 4
stl_branch_far:
  ARRIVE 0xa1
  jal  t0, 12f                     // forwards
11:
  MARK 0xa2
  beq  zero, zero, 13f             // taken
  addi a0, a0, 1                   // never
12:
  CHECK_LINK t0, 11b
  MARK 0xa3
  jal  t1, 11b                     // backwards
  addi a0, a0, 1                   // never
13:
  FAR_JUMP stl_branch_back
  .size stl_branch_far, . - stl_branch_far

  .section .text
  .globl stl_branch
  .type stl_branch, @function
stl_branch:
  STL_ENTER STL_ID_BRANCH

  li   a0, 0                       // signature
  addi t6, ra, 0

  // ---------------------------------------------------------------------
  // 1. jal and jalr
  // ---------------------------------------------------------------------
  jal  t0, 12f                     // forwards
11:
  MARK 0x11
  j    14f
12:
  CHECK_LINK t0, 11b
  MARK 0x12
  jal  t1, 11b                     // backwards
13:
  MARK 0x13                        // never
14:
  CHECK_LINK t1, 13b

  .irp offset, 0x555, -0x556, 0x2aa, -0x2ab, 0x7ff, -0x800, 0
  la   a5, 16f
  li   a4, \offset
  sub  a5, a5, a4
  jalr t0, \offset(a5)
15:
  MARK 0x15                        // never
16:
  CHECK_LINK t0, 15b
  MARK 0x16
  .endr

  la   a5, 18f
  ori  a5, a5, 1                   // the lowest bit of a target does not count
  jalr t0, 0(a5)
17:
  MARK 0x17                        // never
18:
  CHECK_LINK t0, 17b

  la   a5, 20f
  jalr a5, 0(a5)                   // base and link in one register
19:
  MARK 0x19                        // never
20:
  la   t0, 19b
  sub  a4, a5, t0
  SIG_ACC a0, a4, a1

  // ---------------------------------------------------------------------
  // 2. Conditional branches
  // ---------------------------------------------------------------------
  li   a2, 5
  li   a3, -3
  BRANCH beq,  a2, a2, a2, a3, 0x21
  BRANCH bne,  a2, a3, a2, a2, 0x22
  BRANCH blt,  a3, a2, a2, a3, 0x23
  BRANCH bge,  a2, a3, a3, a2, 0x24
  BRANCH bltu, a2, a3, a3, a2, 0x25
  BRANCH bgeu, a3, a2, a2, a3, 0x26

  // ---------------------------------------------------------------------
  // 3. 16-bit jumps and branches, and instructions across a word boundary
  //
  // The part starts on a word boundary. Every 16-bit instruction in it moves
  // what follows by half a word: off the boundary, or back onto it. The
  // comments say where a 32-bit instruction is in two words.
  // ---------------------------------------------------------------------
  .balign 4
  .option push
  .option rvc
  c.j  31f
  .option norvc
  MARK 0x30                        // never
31:
  MARK 0x31                        // in two words, down to 34
  jal  t0, 33f                     // forwards, from and to the middle of a word
32:
  MARK 0x32
  j    34f
33:
  CHECK_LINK t0, 32b
  jal  t1, 32b                     // backwards, the same
34:
  li   a2, 0
  li   a3, 1
  .option rvc
  c.beqz a3, 35f                   // not taken
  c.bnez a2, 35f                   // not taken
  c.beqz a2, 36f                   // taken
35:
  .option norvc
  MARK 0x35                        // never
36:
  MARK 0x36
  .option rvc
  c.bnez a3, 38f                   // taken
37:
  .option norvc
  MARK 0x37                        // never
38:
  la   a5, 40f                     // in two words
  .option rvc
  c.jr a5
39:
  .option norvc
  MARK 0x39                        // never
40:
  la   a5, 42f
  .option rvc
  c.jalr a5
41:
  .option norvc
  MARK 0x41                        // never
42:
  CHECK_LINK ra, 41b               // in two words: c.jalr came to the middle of a word
  .option rvc
  c.jal 44f
43:
  .option norvc
  MARK 0x43                        // never
44:
  CHECK_LINK ra, 43b
  .option rvc
  c.nop                            // off the word boundary again
  .option norvc
  beq  a2, a2, 46f                 // a 32-bit branch from and to the middle of a word
45:
  MARK 0x45                        // never
46:
  MARK 0x46
  .option pop

  // ---------------------------------------------------------------------
  // 4. Far jumps
  //
  // Still in the middle of a word: the jump out is in two words, and the
  // jump back returns to the middle of one. The far code itself is aligned.
  // ---------------------------------------------------------------------
  FAR_JUMP stl_branch_far
stl_branch_back:
  ARRIVE 0xc1

  addi ra, t6, 0
  STL_RETURN STL_ID_BRANCH, STL_EXPECTED_BRANCH
  .size stl_branch, . - stl_branch
