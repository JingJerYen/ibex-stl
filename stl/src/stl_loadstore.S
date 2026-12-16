// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Load and store test.
//
//   uint32_t stl_loadstore(void);   STL_PASS, or what differs in the signature
//
// Everything is done on a few words of the test's own:
//   1. Words with patterns, written and read back: the data paths.
//   2. Stores of a byte, a halfword and a word at each of the four byte
//      offsets: the byte strobes, and the accesses that are split in two
//      because they cross a word boundary.
//   3. Loads of every width and signedness at each offset: the alignment and
//      the sign extension.
//   4. Offsets that have every bit of the immediate at 0 and at 1, and a
//      load that leaves its base register as the destination.
//   5. The 16-bit forms, those relative to the stack pointer included. The
//      stack pointer points into the test's words for a few instructions, so
//      the caller must keep interrupts off.
//   6. Loads of constants from the section .stl_far, which the system puts
//      far from the rest of the library: the high bits of the address. A
//      word written and read back would not do here. A wrong address bit
//      sends both accesses to the same wrong place, and the value comes back
//      right; a constant that was there before is not at the wrong place.
//
// Only addresses the test owns are used, so the signature holds values that
// came out of memory and nothing else.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"

  .option norvc

#define WORDS 8

// Fold the first three words of the block: where a store went, and where it
// did not.
.macro FOLD_BLOCK
  lw   a4, 0(a5)
  SIG_ACC a0, a4, a1
  lw   a4, 4(a5)
  SIG_ACC a0, a4, a1
  lw   a4, 8(a5)
  SIG_ACC a0, a4, a1
.endm

// Fill the first three words with a background.
.macro FILL_BLOCK reg
  sw   \reg, 0(a5)
  sw   \reg, 4(a5)
  sw   \reg, 8(a5)
.endm

// One store at byte offsets 0 to 3 of the second word, onto a background.
.macro STORE_AT_OFFSETS insn, background, value
  li   a2, \background
  li   a3, \value
  .irp offset, 4, 5, 6, 7
  FILL_BLOCK a2
  \insn a3, \offset(a5)
  FOLD_BLOCK
  .endr
.endm

// One load at byte offsets 0 to 3 of the second word.
.macro LOAD_AT_OFFSETS insn
  .irp offset, 4, 5, 6, 7
  \insn a4, \offset(a5)
  SIG_ACC a0, a4, a1
  .endr
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_loadstore_data:
  .space 4 * WORDS

// After the code that other tests have in this section, so that what the
// core fetches ahead of their last jump is still inside the section.
  .section .stl_far.z, "ax"
  .balign 4
stl_loadstore_far:
  .word 0x5ac3961e, 0xa53c69e1, 0x0ff0f00f, 0xc3a5781b
  .size stl_loadstore_far, . - stl_loadstore_far

  .section .text
  .globl stl_loadstore
  .type stl_loadstore, @function
stl_loadstore:
  STL_ENTER STL_ID_LOADSTORE

  li   a0, 0                       // signature
  la   a5, stl_loadstore_data

  // ---------------------------------------------------------------------
  // 1. Words
  // ---------------------------------------------------------------------
  .irp pattern, 0x00000000, 0xffffffff, 0x55555555, 0xaaaaaaaa, 0x33333333, 0xcccccccc, \
                0x0f0f0f0f, 0xf0f0f0f0, 0x00ff00ff, 0xff00ff00, 0x0000ffff, 0xffff0000
  li   a3, \pattern
  sw   a3, 0(a5)
  not  a2, a3
  sw   a2, 4(a5)                   // the bus does not keep the value by itself
  lw   a4, 0(a5)
  SIG_ACC a0, a4, a1
  lw   a4, 4(a5)
  SIG_ACC a0, a4, a1
  .endr

  // Each word of the block gets a value of its own, written upwards and read
  // downwards: the address must select the word.
  li   a3, 0x01234567
  li   a2, 0x11111111
  addi t0, a5, 0
  li   t1, WORDS
1:
  sw   a3, 0(t0)
  add  a3, a3, a2
  addi t0, t0, 4
  addi t1, t1, -1
  bnez t1, 1b
  li   t1, WORDS
2:
  addi t0, t0, -4
  lw   a4, 0(t0)
  SIG_ACC a0, a4, a1
  addi t1, t1, -1
  bnez t1, 2b

  // ---------------------------------------------------------------------
  // 2. Stores at every offset
  // ---------------------------------------------------------------------
  STORE_AT_OFFSETS sb, 0x00000000, 0xffffffa5
  STORE_AT_OFFSETS sb, 0xffffffff, 0x0000005a
  STORE_AT_OFFSETS sh, 0x00000000, 0xffffa55a
  STORE_AT_OFFSETS sh, 0xffffffff, 0x00005aa5
  STORE_AT_OFFSETS sw, 0x00000000, 0xa55a3cc3
  STORE_AT_OFFSETS sw, 0xffffffff, 0x5aa5c33c

  // ---------------------------------------------------------------------
  // 3. Loads at every offset
  //
  // Every byte of the three words is different, and the bytes that a load
  // sign-extends from come with their top bit set and clear.
  // ---------------------------------------------------------------------
  li   a3, 0x84038201
  sw   a3, 0(a5)
  li   a3, 0x08870685
  sw   a3, 4(a5)
  li   a3, 0x8c0b8a09
  sw   a3, 8(a5)
  LOAD_AT_OFFSETS lb
  LOAD_AT_OFFSETS lbu
  LOAD_AT_OFFSETS lh
  LOAD_AT_OFFSETS lhu
  LOAD_AT_OFFSETS lw
  li   a3, 0x7bfc7dfe
  sw   a3, 0(a5)
  li   a3, 0xf778f97a
  sw   a3, 4(a5)
  li   a3, 0x73f475f6
  sw   a3, 8(a5)
  LOAD_AT_OFFSETS lb
  LOAD_AT_OFFSETS lbu
  LOAD_AT_OFFSETS lh
  LOAD_AT_OFFSETS lhu
  LOAD_AT_OFFSETS lw

  // ---------------------------------------------------------------------
  // 4. Offsets
  // ---------------------------------------------------------------------
  li   a3, 0x13579bdf
  .irp offset, 0x555, -0x556, 0x2aa, -0x2ab, 0x7ff, -0x800, 1, -1
  addi a3, a3, 0x135
  addi t0, a5, 4
  li   t1, \offset
  sub  t0, t0, t1                  // so that offset(t0) is the second word
  sw   a3, \offset(t0)
  lw   a4, \offset(t0)
  SIG_ACC a0, a4, a1
  lbu  a4, \offset(t0)
  SIG_ACC a0, a4, a1
  lw   t0, \offset(t0)             // base and destination are the same register
  SIG_ACC a0, t0, a1
  .endr

  // ---------------------------------------------------------------------
  // 5. The 16-bit forms
  // ---------------------------------------------------------------------
  li   a3, 0x2468ace0
  li   a2, 0x0eca8642
  addi t0, sp, 0
  .option push
  .option rvc
  c.sw a3, 0(a5)
  c.sw a2, 4(a5)
  c.sw a3, 28(a5)
  c.lw a4, 4(a5)
  c.lw a2, 28(a5)
  c.lw a3, 0(a5)
  .option pop
  SIG_ACC a0, a4, a1
  SIG_ACC a0, a2, a1
  SIG_ACC a0, a3, a1

  li   a3, 0x369cf258
  li   a2, 0x147ad036
  addi sp, a5, 0                   // the stack pointer points into the block for a moment
  .option push
  .option rvc
  c.swsp a2, 8(sp)
  c.swsp a3, 12(sp)
  c.swsp a2, 24(sp)
  c.lwsp a4, 8(sp)
  c.lwsp t1, 12(sp)
  c.lwsp t2, 24(sp)
  .option pop
  addi sp, t0, 0
  SIG_ACC a0, a4, a1
  SIG_ACC a0, t1, a1
  SIG_ACC a0, t2, a1

  // The larger offsets. The base is that much below the second word, and
  // the other side of each access is a 32-bit instruction with offset 4: a
  // 16-bit store and a 16-bit load that go wrong the same way would agree.
.macro C_OFFSET base, store, load, offset
  addi a3, a3, 0x135
  addi \base, a5, 4 - \offset
  .option push
  .option rvc
  \store a3, \offset(\base)
  .option pop
  lw   a4, 4(a5)
  SIG_ACC a0, a4, a1
  not  a4, a3
  sw   a4, 4(a5)
  .option push
  .option rvc
  \load a4, \offset(\base)
  .option pop
  SIG_ACC a0, a4, a1
.endm
  .irp offset, 32, 64, 96, 124
  C_OFFSET a2, c.sw, c.lw, \offset
  .endr
  .irp offset, 32, 64, 128, 192, 252
  C_OFFSET sp, c.swsp, c.lwsp, \offset
  .endr
  addi sp, t0, 0

  // ---------------------------------------------------------------------
  // 6. Constants far away
  // ---------------------------------------------------------------------
  la   t0, stl_loadstore_far
  .irp offset, 0, 4, 8, 12
  lw   a4, \offset(t0)
  SIG_ACC a0, a4, a1
  .endr
  lhu  a4, 6(t0)
  SIG_ACC a0, a4, a1
  lbu  a4, 13(t0)
  SIG_ACC a0, a4, a1
  // and across a word boundary: the address of the second half
  .irp offset, 1, 7, 10
  lw   a4, \offset(t0)
  SIG_ACC a0, a4, a1
  .endr
  lhu  a4, 3(t0)
  SIG_ACC a0, a4, a1
  lh   a4, 11(t0)
  SIG_ACC a0, a4, a1

  STL_RETURN STL_ID_LOADSTORE, STL_EXPECTED_LOADSTORE
  .size stl_loadstore, . - stl_loadstore
