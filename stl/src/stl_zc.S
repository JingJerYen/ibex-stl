// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Test of the 16-bit instructions of Zcb and Zcmp.
//
//   uint32_t stl_zc_<n>(void);   STL_PASS, or what differs in the signature
//
//   0       Zcb; there if the core has it (stl_config.h)
//   1 to 7  Zcmp; the same
//
// Zcb has short forms of instructions the core has anyway. Each gets a few
// register numbers and operands, so that every bit of its fields is at 0 and
// at 1:
//   0       Loads and stores of a byte and a halfword, at every offset.
//           Multiplication, complement, and the extensions of a byte or
//           halfword.
//
// An instruction of Zcmp is carried out as a row of others, which the decoder
// makes one after the other:
//   1 to 4  cm.push and cm.pop with every list of registers, and every
//           adjustment of the stack pointer. After the push, the whole block
//           the stack pointer points into goes into the signature; after the
//           pop, every register that can be in a list. So does the stack
//           pointer.
//   5       cm.popret and cm.popretz: where they return to, and what is in a0.
//   6, 7    cm.mvsa01 and cm.mva01s with every register in both places.
//
// The decoder has to stay at a step as long as the one before it is held up.
// So 4 and 5 also have a stack pointer that is not aligned, where each store
// and load takes two accesses, and 7 has moves behind a division and behind a
// load of what is moved.
//
// The stack pointer points into the test's own data meanwhile, so the caller
// must keep interrupts off. What happens when one of these instructions traps
// half way is in stl_trap, and the encodings that are reserved in stl_decode.
//
// The instructions are written as numbers: an assembler needs to know neither
// of the two extensions.
//
// The test uses ra, sp and s0 to s11, and puts them back.

#include "stl_asm.h"
#include "stl_config.h"

#if defined(STL_CFG_ZCB) || defined(STL_CFG_ZCMP)

  .option norvc

// Registers with a fixed job. The signature is not in a0, as these
// instructions use a0 to a5.
//   t5  signature
//   t6  scratch of the signature step
//   t4  the block the loads and stores work on
//   t1  return address of the subroutines below
//   t0, t2, t3  scratch

// Pushing the longest list with the largest adjustment takes 112 bytes.
#define WORDS 28
#define SAVED 14

.macro FOLD reg
  SIG_ACC t5, \reg, t6
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_zc_block:
  .space 4 * WORDS
stl_zc_save:
  .space 4 * SAVED

  .section .text

#ifdef STL_CFG_ZCB
// A load or store of Zcb. `data` and `base` are the numbers of two registers
// out of x8 to x15.
.macro ZCB_MEM op, data, offset, base
  .2byte \op | ((\base - 8) << 7) | ((\data - 8) << 2) | ((\offset & 1) << 6) | ((\offset & 2) << 4)
.endm

#define C_LBU 0x8000
#define C_LHU 0x8400
#define C_LH 0x8440
#define C_SB 0x8800
#define C_SH 0x8c00

.macro LOAD op, data, offset, base
  addi x\base, t4, 0
  li   x\data, 0
  ZCB_MEM \op, \data, \offset, \base
  FOLD x\data
.endm

// Onto two words of background; both are folded.
.macro STORE op, data, offset, base
  li   t0, 0x3cc3a55a
  sw   t0, 0(t4)
  sw   t0, 4(t4)
  addi x\base, t4, 0
  li   x\data, 0x817e42bd + \data
  ZCB_MEM \op, \data, \offset, \base
  lw   t0, 0(t4)
  FOLD t0
  lw   t0, 4(t4)
  FOLD t0
.endm

// An operation on one register, x8 to x15.
#define C_ZEXT_B 0
#define C_SEXT_B 1
#define C_ZEXT_H 2
#define C_SEXT_H 3
#define C_NOT 5

.macro UNARY op, reg, value
  li   x\reg, \value
  .2byte 0x9c61 | ((\reg - 8) << 7) | (\op << 2)
  FOLD x\reg
.endm

.macro C_MUL rd, rs2, a, b
  li   x\rd, \a
  li   x\rs2, \b
  .2byte 0x9c41 | ((\rd - 8) << 7) | ((\rs2 - 8) << 2)
  FOLD x\rd
.endm
#endif

#ifdef STL_CFG_ZCMP
// `list` is 4 for ra alone, 5 for ra and s0, and so on up to 14 for ra and s0
// to s9; 15 is ra and s0 to s11. `extra` adds 16 bytes each to the room the
// registers need.
#define CM_PUSH 0xb802
#define CM_POP 0xba02
#define CM_POPRETZ 0xbc02
#define CM_POPRET 0xbe02
.macro ZCMP_STACK op, list, extra
  .2byte \op | (\list << 4) | (\extra << 2)
.endm

// Moves between a0, a1 and two registers out of s0 to s7.
#define CM_MVSA01 0xac22
#define CM_MVA01S 0xac62
.macro ZCMP_MOVE op, r1, r2
  .2byte \op | (\r1 << 7) | (\r2 << 2)
.endm

// Everything that can be in a list.
.macro FOR_LISTED m, arg
  \m ra, 1, \arg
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
.macro SET_REG reg, n, inv
  li   \reg, (0x5ac30000 + \n * 0x00010409) ^ \inv
.endm

.macro FOLD_REG reg, n, unused
  FOLD \reg
.endm

// Subroutines, called with `jal t1`: ra is one of the registers under test.

// A value of its own in every word of the block and in every register, and
// the stack pointer at the end of the block.
stl_zc_prepare:
  addi sp, t4, 0
  li   t0, 0x3c690f96
  li   t2, 0x01030711
  li   t3, WORDS
1:
  sw   t0, 0(sp)
  add  t0, t0, t2
  addi sp, sp, 4
  addi t3, t3, -1
  bnez t3, 1b
stl_zc_set:
  FOR_LISTED SET_REG, 0
  jr   t1

// The other value in every register.
stl_zc_set_other:
  FOR_LISTED SET_REG, 0xffffffff
  jr   t1

stl_zc_fold_block:
  sub  t0, sp, t4
  FOLD t0
  addi t2, t4, 0
  li   t3, WORDS
1:
  lw   t0, 0(t2)
  FOLD t0
  addi t2, t2, 4
  addi t3, t3, -1
  bnez t3, 1b
  jr   t1

stl_zc_fold_regs:
  sub  t0, sp, t4
  FOLD t0
  FOR_LISTED FOLD_REG
  jr   t1

.macro PUSH_POP list, extra, shift=0
  jal  t1, stl_zc_prepare
  addi sp, sp, -\shift
  div  t0, t4, t3                  // the push has to wait for this one
  ZCMP_STACK CM_PUSH, \list, \extra
  jal  t1, stl_zc_fold_block
  jal  t1, stl_zc_set_other
  ZCMP_STACK CM_POP, \list, \extra
  jal  t1, stl_zc_fold_regs
.endm

// Push the address to return to, and return to it.
.macro RETURN op, list, extra, shift=0
  jal  t1, stl_zc_prepare
  addi sp, sp, -\shift
  la   ra, 771f
  li   a0, 0x2d96c35a
  ZCMP_STACK CM_PUSH, \list, \extra
  jal  t1, stl_zc_set_other
  ZCMP_STACK \op, \list, \extra
  FOLD t4                          // not reached
771:
  la   t0, 771b
  sub  ra, ra, t0                  // 0: the address was the one that was pushed
  FOLD a0
  jal  t1, stl_zc_fold_regs
.endm

.macro MOVE_TO_S r1, r2
  jal  t1, stl_zc_set
  li   a0, 0x1e87a5d2
  li   a1, 0xd2784b69
  ZCMP_MOVE CM_MVSA01, \r1, \r2
  FOLD a0
  FOLD a1
  jal  t1, stl_zc_fold_regs
.endm

.macro MOVE_TO_A r1, r2
  li   a0, 0
  li   a1, 0
  ZCMP_MOVE CM_MVA01S, \r1, \r2
  FOLD a0
  FOLD a1
.endm

// The first move waits for a division, then the second one for the first,
// which waits for a load of its register, `src`.
.macro MOVE_LATE op, r1, r2, src
  jal  t1, stl_zc_set
  li   a0, 0x1e87a5d2
  li   a1, 0xd2784b69
  div  t0, a0, a1
  ZCMP_MOVE \op, \r1, \r2
  FOLD a0
  FOLD a1
  jal  t1, stl_zc_fold_regs
  sw   t5, 0(t4)
  lw   \src, 0(t4)
  ZCMP_MOVE \op, \r1, \r2
  FOLD a0
  FOLD a1
  jal  t1, stl_zc_fold_regs
.endm
#endif

// What a part starts with: the registers are put aside, and the signature is
// 0. Returns to t1.
stl_zc_begin:
  la   t0, stl_zc_save
  sw   ra, 0(t0)
  sw   sp, 4(t0)
  .set stl_zc_i, 2
  .irp reg, s0, s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11
  sw   \reg, 4 * stl_zc_i(t0)
  .set stl_zc_i, stl_zc_i + 1
  .endr

  li   t5, 0                       // signature
  la   t4, stl_zc_block
  addi sp, t4, 0                   // the signature has where it is in the block
  jr   t1

// And what it ends with: the signature goes to a0. Returns to t1.
stl_zc_end:
  la   t0, stl_zc_save
  lw   ra, 0(t0)
  lw   sp, 4(t0)
  .set stl_zc_i, 2
  .irp reg, s0, s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11
  lw   \reg, 4 * stl_zc_i(t0)
  .set stl_zc_i, stl_zc_i + 1
  .endr
  addi a0, t5, 0
  jr   t1

#ifdef STL_CFG_ZCB
STL_PART_BEGIN(ZC, zc, 0)
  jal  t1, stl_zc_begin

  // Loads and stores
  li   t0, 0x7ec3a518              // each halfword has another sign
  sw   t0, 0(t4)
  li   t0, 0x942b61f6
  sw   t0, 4(t4)
  LOAD C_LBU, 8, 0, 15
  LOAD C_LBU, 15, 1, 8
  LOAD C_LBU, 10, 2, 13
  LOAD C_LBU, 13, 3, 10
  LOAD C_LHU, 8, 0, 15
  LOAD C_LHU, 15, 2, 8
  LOAD C_LHU, 10, 2, 13
  LOAD C_LHU, 13, 0, 10
  LOAD C_LH, 8, 0, 15
  LOAD C_LH, 15, 2, 8
  LOAD C_LH, 10, 2, 13
  LOAD C_LH, 13, 0, 10
  STORE C_SB, 8, 0, 15
  STORE C_SB, 15, 1, 8
  STORE C_SB, 10, 2, 13
  STORE C_SB, 13, 3, 10
  STORE C_SH, 8, 0, 15
  STORE C_SH, 15, 2, 8
  STORE C_SH, 10, 2, 13
  STORE C_SH, 13, 0, 10

  // Operations
  C_MUL 8, 15, 0x00012345, 0x0000fedb
  C_MUL 15, 8, 0xffffffff, 0x5a5a5a5a
  C_MUL 10, 13, 0x89abcdef, 0x00000003
  C_MUL 13, 10, 0x10000001, 0x76543210
  C_MUL 9, 11, 0x0badcafe, 0x13579bdf
  C_MUL 12, 14, 0xfedc1234, 0x00c0ffee
  C_MUL 11, 8, 0x3c3c5a5b, 0x80000001
  C_MUL 14, 9, 0x0000ffff, 0xffff0001
#ifdef STL_CFG_BITMANIP
  .irp op, C_ZEXT_B, C_SEXT_B, C_ZEXT_H, C_SEXT_H, C_NOT
#else
  .irp op, C_ZEXT_B, C_NOT
#endif
  UNARY \op, 8, 0xffffffff
  UNARY \op, 15, 0x00000000
  UNARY \op, 10, 0xa5c3695a
  UNARY \op, 13, 0x5a3c96a5
  .endr
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 0)
#endif

#ifdef STL_CFG_ZCMP
// ---------------------------------------------------------------------
// cm.push and cm.pop
//
// The registers of a list need 16, 32, 48 or 64 bytes. Each of the four comes
// with each of the four additions to it.
// ---------------------------------------------------------------------
STL_PART_BEGIN(ZC, zc, 1)
  jal  t1, stl_zc_begin
  PUSH_POP 4, 0
  PUSH_POP 5, 1
  PUSH_POP 6, 2
  PUSH_POP 7, 3
  PUSH_POP 8, 0
  PUSH_POP 9, 1
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 1)

STL_PART_BEGIN(ZC, zc, 2)
  jal  t1, stl_zc_begin
  PUSH_POP 10, 2
  PUSH_POP 11, 3
  PUSH_POP 12, 0
  PUSH_POP 13, 1
  PUSH_POP 14, 2
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 2)

STL_PART_BEGIN(ZC, zc, 3)
  jal  t1, stl_zc_begin
  PUSH_POP 14, 3
  PUSH_POP 15, 0
  PUSH_POP 15, 1
  PUSH_POP 15, 2
  PUSH_POP 15, 3
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 3)

STL_PART_BEGIN(ZC, zc, 4)
  jal  t1, stl_zc_begin
  PUSH_POP 4, 0, 1
  PUSH_POP 5, 3, 2
  PUSH_POP 7, 2, 3
  PUSH_POP 10, 1, 1
  PUSH_POP 13, 2, 3
  PUSH_POP 15, 0, 2
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 4)

// ---------------------------------------------------------------------
// cm.popret and cm.popretz
// ---------------------------------------------------------------------
STL_PART_BEGIN(ZC, zc, 5)
  jal  t1, stl_zc_begin
  RETURN CM_POPRET, 4, 3
  RETURN CM_POPRET, 11, 0
  RETURN CM_POPRET, 15, 2
  RETURN CM_POPRETZ, 4, 0
  RETURN CM_POPRETZ, 11, 3
  RETURN CM_POPRETZ, 15, 1
  RETURN CM_POPRET, 4, 1, 1
  RETURN CM_POPRET, 8, 2, 3
  RETURN CM_POPRETZ, 4, 2, 3
  RETURN CM_POPRETZ, 13, 2, 1
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 5)

// ---------------------------------------------------------------------
// cm.mvsa01 and cm.mva01s
// ---------------------------------------------------------------------
STL_PART_BEGIN(ZC, zc, 6)
  jal  t1, stl_zc_begin
  .irp r1, 0, 1, 2, 3, 4, 5, 6, 7
  MOVE_TO_S \r1, (\r1 ^ 7)
  MOVE_TO_S \r1, ((\r1 + 1) & 7)
  MOVE_TO_S \r1, (\r1 ^ 2)
  MOVE_TO_S \r1, (\r1 ^ 4)
  .endr
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 6)

STL_PART_BEGIN(ZC, zc, 7)
  jal  t1, stl_zc_begin
  jal  t1, stl_zc_set
  .irp r1, 0, 1, 2, 3, 4, 5, 6, 7
  MOVE_TO_A \r1, (\r1 ^ 7)
  MOVE_TO_A \r1, \r1
  .endr
  MOVE_LATE CM_MVSA01, 0, 7, a0
  MOVE_LATE CM_MVSA01, 5, 2, a0
  MOVE_LATE CM_MVA01S, 0, 2, s0
  MOVE_LATE CM_MVA01S, 7, 5, s7
  jal  t1, stl_zc_end
STL_PART_END(ZC, zc, 7)
#endif

#endif  // STL_CFG_ZCB || STL_CFG_ZCMP
