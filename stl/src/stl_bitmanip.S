// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Bit manipulation test.
//
//   uint32_t stl_bitmanip_<n>(void);   STL_PASS, or what differs in the signature
//
//   0 to 3  the operand table, 20 of its entries in each part
//   4, 5    the pairs of irregular values; part 5 also has the forms that take
//           the second operand from the instruction
//
// Built if the core has bit manipulation (STL_CFG_BITMANIP in stl_config.h):
// Zba, Zbb and Zbs, which is Ibex's RV32BBalanced. With RV32BFull
// (STL_CFG_BITMANIP_FULL) there are Zbc, Zbkb and Zbkx as well.
//
// Every instruction is run over the same pairs of operands:
//   1. The operand table of the data-path tests, each entry with the next one.
//      Corner values and a walking bit, against zeros and against ones: that
//      is what the counters, the byte-wise operations and the shifter need.
//   2. Pairs of irregular values. The second one often has small numbers in
//      its nibbles or bytes: the crossbar (xperm) takes it as a list of places
//      to pick from, and gives 0 for a number that is too large.
// An instruction with one operand takes the first one.
//
// Then the forms that take the second operand from the instruction. They are
// the same for the ALU, and are there for the decoder. That the encodings in
// between are refused is tested in stl_decode, and the 16-bit forms that Zcb
// has for some of these instructions in stl_zc.
//
// The instructions are written as numbers: the assembler does not have to know
// the extensions.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"
#include "stl_config.h"

#ifdef STL_CFG_BITMANIP

#include "stl_operands.inc"

  .option norvc

// Registers with a fixed job, besides a0, a1 and a4 of the signature:
//   a2, a3  the operands
//   a5, a7  the next pair, and the end of the pairs; a5 counts in the end
//   t4      the distance from one pair to the next
//   t3, t5  return addresses of the two subroutines

// An instruction with two operands, by its function codes in bits 31 to 25 and
// 14 to 12, and one with a constant in bits 31 to 20.
.macro OP_R f7, f3
  .insn r 0x33, \f3, \f7, a4, a2, a3
  SIG_ACC a0, a4, a1
.endm
.macro OP_I imm, f3
  .insn i 0x13, \f3, a4, a2, \imm
  SIG_ACC a0, a4, a1
.endm

  .section .rodata
  .balign 4
stl_bitmanip_table:
  STL_OPERAND_TABLE
stl_bitmanip_table_last:
  .word 0x00000000                 // the partner of the last entry: the first
stl_bitmanip_pairs:
  .word 0x7daaac9c, 0x44666752,  0x7fe26173, 0x03000201
  .word 0x0048d120, 0x17721546,  0x00ff00ff, 0x36635107
  .word 0xa069374b, 0x16320223,  0xcd5b6aad, 0x03773570
  .word 0x43f35f16, 0xe8566878,  0xdf5ecb29, 0x17655347
  .word 0xf32d8b35, 0x46204655,  0x4c6e538b, 0x60735552
  .word 0xef5f2583, 0x01010001,  0x8bc9061a, 0xb412ca4b
  .word 0x00000008, 0x12112425,  0x35714fdf, 0x10127356
  .word 0x8b5af321, 0x51471614,  0x00300004, 0xd0385b4d
  .word 0x9703d20d, 0x45502636,  0x0938233c, 0x24463011
  .word 0xc9d47b72, 0x13767061,  0x20020080, 0x01030103
  .word 0xaf0cbf2f, 0x74477561,  0x2c300553, 0x909febbc
  .word 0x12345678, 0x4000405a,  0xf7ffffff, 0x080eb909
stl_bitmanip_pairs_end:

  .section .text

// Every instruction on the operands in a2 and a3.
  .type stl_bitmanip_pair, @function
stl_bitmanip_pair:
  // Zba
  OP_R 0x10, 2                     // sh1add
  OP_R 0x10, 4                     // sh2add
  OP_R 0x10, 6                     // sh3add
  // Zbb
  OP_R 0x20, 7                     // andn
  OP_R 0x20, 6                     // orn
  OP_R 0x20, 4                     // xnor
  OP_R 0x05, 4                     // min
  OP_R 0x05, 5                     // minu
  OP_R 0x05, 6                     // max
  OP_R 0x05, 7                     // maxu
  OP_R 0x30, 1                     // rol
  OP_R 0x30, 5                     // ror
  OP_I 0x600, 1                    // clz
  OP_I 0x601, 1                    // ctz
  OP_I 0x602, 1                    // cpop
  OP_I 0x604, 1                    // sext.b
  OP_I 0x605, 1                    // sext.h
  .insn r 0x33, 4, 0x04, a4, a2, x0  // zext.h
  SIG_ACC a0, a4, a1
  OP_I 0x287, 5                    // orc.b
  OP_I 0x698, 5                    // rev8
  // Zbs
  OP_R 0x24, 1                     // bclr
  OP_R 0x14, 1                     // bset
  OP_R 0x34, 1                     // binv
  OP_R 0x24, 5                     // bext
#ifdef STL_CFG_BITMANIP_FULL
  // Zbc
  OP_R 0x05, 1                     // clmul
  OP_R 0x05, 2                     // clmulr
  OP_R 0x05, 3                     // clmulh
  // Zbkb
  OP_R 0x04, 4                     // pack
  OP_R 0x04, 7                     // packh
  OP_I 0x687, 5                    // brev8
  OP_I 0x08f, 1                    // zip
  OP_I 0x08f, 5                    // unzip
  // Zbkx
  OP_R 0x14, 2                     // xperm4
  OP_R 0x14, 4                     // xperm8
#endif
  jr   t3
  .size stl_bitmanip_pair, . - stl_bitmanip_pair

// The pairs from a5 up to a7, t4 bytes apart. Goes on with the signature in
// a0. Returns to t5.
  .type stl_bitmanip_pairs_from, @function
stl_bitmanip_pairs_from:
1:
  lw   a2, 0(a5)
  lw   a3, 4(a5)
  jal  t3, stl_bitmanip_pair
  add  a5, a5, t4
  bltu a5, a7, 1b
  jr   t5
  .size stl_bitmanip_pairs_from, . - stl_bitmanip_pairs_from

STL_PART_BEGIN(BITMANIP, bitmanip, 0)
  li   a0, 0                       // signature
  li   t4, 4
  la   a5, stl_bitmanip_table
  la   a7, stl_bitmanip_table + 4 * 20
  jal  t5, stl_bitmanip_pairs_from
STL_PART_END(BITMANIP, bitmanip, 0)

STL_PART_BEGIN(BITMANIP, bitmanip, 1)
  li   a0, 0                       // signature
  li   t4, 4
  la   a5, stl_bitmanip_table + 4 * 20
  la   a7, stl_bitmanip_table + 4 * 40
  jal  t5, stl_bitmanip_pairs_from
STL_PART_END(BITMANIP, bitmanip, 1)

STL_PART_BEGIN(BITMANIP, bitmanip, 2)
  li   a0, 0                       // signature
  li   t4, 4
  la   a5, stl_bitmanip_table + 4 * 40
  la   a7, stl_bitmanip_table + 4 * 60
  jal  t5, stl_bitmanip_pairs_from
STL_PART_END(BITMANIP, bitmanip, 2)

STL_PART_BEGIN(BITMANIP, bitmanip, 3)
  li   a0, 0                       // signature
  li   t4, 4
  la   a5, stl_bitmanip_table + 4 * 60
  la   a7, stl_bitmanip_table_last
  jal  t5, stl_bitmanip_pairs_from
STL_PART_END(BITMANIP, bitmanip, 3)

STL_PART_BEGIN(BITMANIP, bitmanip, 4)
  li   a0, 0                       // signature
  li   t4, 8
  la   a5, stl_bitmanip_pairs
  la   a7, stl_bitmanip_pairs + 8 * 16
  jal  t5, stl_bitmanip_pairs_from
STL_PART_END(BITMANIP, bitmanip, 4)

STL_PART_BEGIN(BITMANIP, bitmanip, 5)
  li   a0, 0                       // signature
  li   t4, 8
  la   a5, stl_bitmanip_pairs + 8 * 16
  la   a7, stl_bitmanip_pairs_end
  jal  t5, stl_bitmanip_pairs_from

  // The second operand in the instruction, with the shifts of RV32I: the decoder
  // tells them apart by the same bits. 10 and 21 are 01010 and 10101. The other
  // numbers are next to an instruction with one operand, which has its own code
  // in their place: 1 to ctz, 7 to orc.b, 15 to zip, 24 to rev8. Both values of
  // the bit in question are needed, so all of it is done on a2 and on ~a2.
  li   a2, 0x5a3c96a5
  li   a5, 2
3:
  .irp n, 1, 7, 10, 15, 21, 24
  OP_I 0x000 | \n, 1               // slli
  OP_I 0x000 | \n, 5               // srli
  OP_I 0x400 | \n, 5               // srai
  OP_I 0x600 | \n, 5               // rori
  OP_I 0x480 | \n, 1               // bclri
  OP_I 0x280 | \n, 1               // bseti
  OP_I 0x680 | \n, 1               // binvi
  OP_I 0x480 | \n, 5               // bexti
  .endr
  not  a2, a2
  addi a5, a5, -1
  bnez a5, 3b
STL_PART_END(BITMANIP, bitmanip, 5)

#endif  // STL_CFG_BITMANIP
