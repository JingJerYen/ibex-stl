// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Decoder test: the encodings next to the valid ones.
//
//   uint32_t stl_decode_<n>(void);   STL_PASS, or what differs in the signature
//
// The other tests execute the instructions the core has. This one executes
// what it does not have: encodings that differ from a valid one in a bit or
// in one field, and that a fault-free core refuses with an illegal
// instruction exception. A decoder that takes one of them for its valid
// neighbour does not trap, and that is what the test finds.
//
//   0     The major opcodes that RV32IMC does not use. The privileged
//         instructions with one bit of their code the other way round, and with
//         a register number where there has to be none.
//   1     For every opcode, the function codes it does not have.
//   2, 3  The control and status registers next to the ones that exist: for
//         every register the core has, the addresses that differ in one bit
//         and are not registers themselves.
//   4     The 16-bit encodings that are reserved or belong to an extension the
//         core does not have. fence and fence.i, which are valid and do nothing
//         a program can see. A row of instructions that trap, with minstret
//         counting: it must not count them.
//
// The probes stand one after the other, four bytes each, and the handler
// returns behind the one that trapped. It folds the cause, the trap value,
// which is the encoding, and the distance to the trap before: 4, unless a
// probe in between was executed instead of refused.
//
// What is refused depends on the configuration of the core. The lists below
// are for RV32IMC without a PMP; what a core has beyond that (stl_config.h) is
// taken out of them. With bit manipulation, the neighbours of its instructions
// are added.
//
// For this the test takes over the trap vector. It changes, and puts back
// before it returns: mtvec, mstatus, mie, mepc, mcause, mtval, the Ibex
// register cpuctrlsts, and in part 4 mcountinhibit and minstret, which comes
// back behind by a few instructions. Interrupts are off while it runs. It must not be called from a trap handler.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"
#include "stl_config.h"

  .option norvc

// The rest of a list: values that are there unless the core has the feature.
#define STL_LIST(...) __VA_ARGS__
#ifdef STL_CFG_ZCB
#define UNLESS_ZCB(...)
#else
#define UNLESS_ZCB STL_LIST
#endif
#ifdef STL_CFG_ZCMP
#define UNLESS_ZCMP(...)
#else
#define UNLESS_ZCMP STL_LIST
#endif
#ifdef STL_CFG_PMP
#define UNLESS_PMP(...)
#else
#define UNLESS_PMP STL_LIST
#endif
// Function codes of operations with function code 5 in bits 14 to 12 that bit
// manipulation has: minu, bext and ror, and with a constant bexti and rori.
#ifdef STL_CFG_BITMANIP
#define UNLESS_BITMANIP(...)
#define IS_BITMANIP_5(f7) ((f7) == 0x05 || (f7) == 0x24 || (f7) == 0x30)
#define IS_BITMANIP_5I(f7) ((f7) == 0x24 || (f7) == 0x30)
#else
#define UNLESS_BITMANIP STL_LIST
#define IS_BITMANIP_5(f7) 0
#define IS_BITMANIP_5I(f7) 0
#endif
// c.sext.b, c.zext.h and c.sext.h are there with Zcb and Zbb only.
#if defined(STL_CFG_ZCB) && defined(STL_CFG_BITMANIP)
#define UNLESS_ZCB_ZBB(...)
#else
#define UNLESS_ZCB_ZBB STL_LIST
#endif

#define CSR_CPUCTRLSTS 0x7c0

#define MSTATUS_MPIE 0x80
#define MSTATUS_MPP 0x1800

// Registers with a fixed job, besides a0, a1 and a4 of the signature:
//   a2  the block the application's registers are saved in
//   a5  scratch
//   t5  scratch of the handler
//   t6  where the trap before this one was

// A run of probes. Before the first one, the trap before is taken to be four
// bytes ahead of it; after the last one, it has to be the last one.
.macro PROBES_BEGIN
  la   t6, 771f - 4
771:
.endm

.macro PROBES_END
772:
  la   a4, 772b - 4
  sub  a4, a4, t6                  // 0: the last probe trapped as well
  SIG_ACC a0, a4, a1
.endm

// One probe is one word. A 16-bit encoding gets a c.nop to fill it.
.macro P32 word:vararg
  .word \word
.endm

.macro P16 half:vararg
  .2byte \half, 0x0001
.endm

// A 32-bit encoding from its fields.
#define ENC_R(f7, rs2, rs1, f3, rd, opcode) \
  (((f7) << 25) | ((rs2) << 20) | ((rs1) << 15) | ((f3) << 12) | ((rd) << 7) | (opcode))
#define ENC_I(imm, rs1, f3, rd, opcode) \
  (((imm) << 20) | ((rs1) << 15) | ((f3) << 12) | ((rd) << 7) | (opcode))

// A function code `f3` that `opcode` does not have: once with every other
// field 0, once with every other bit 1.
.macro NO_F3 opcode, f3
  P32 ENC_I(0, 0, \f3, 0, \opcode)
  P32 ENC_I(0xfff, 31, \f3, 31, \opcode)
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_decode_save:
  .space 4 * 7

  .section .text

  // Ibex takes an exception at mtvec and interrupt n at mtvec + 4n, and
  // mtvec is a multiple of 256.
  .balign 256
stl_decode_vectors:
  j    stl_decode_exception
  .rept 31
  j    stl_decode_unexpected
  .endr

stl_decode_exception:
  csrr a4, mcause
  SIG_ACC a0, a4, a1
  csrr a4, mtval
  SIG_ACC a0, a4, a1
  csrr t5, mepc
  sub  a4, t5, t6                  // 4: the probe behind the last one that trapped
  SIG_ACC a0, a4, a1
  addi t6, t5, 0
  addi t5, t5, 4
  csrw mepc, t5
  mret

// An interrupt: none is enabled, so only a non-maskable one gets here. The
// test cannot pass after that.
stl_decode_unexpected:
  ori  a0, a0, 1
  slli a0, a0, 1
  mret

// What a part starts with: the application's registers are put aside, and the
// signature is 0. Returns to t0.
stl_decode_begin:
  li   a0, 0                       // signature

  la   a2, stl_decode_save
  // Every trap of the test is taken in machine mode and returns to it.
  li   a5, MSTATUS_MPP | MSTATUS_MPIE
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
  la   a5, stl_decode_vectors
  csrrw a5, mtvec, a5
  sw   a5, 24(a2)
  jr   t0

// And what it ends with. Returns to t0.
stl_decode_end:
  lw   a5, 24(a2)
  csrw mtvec, a5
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

STL_PART_BEGIN(DECODE, decode, 0)
  jal  t0, stl_decode_begin

  // ---------------------------------------------------------------------
  // Major opcodes
  //
  // Bits 6 to 2 of a 32-bit instruction; RV32IMC uses eleven of the 32
  // values. 0x16 is the opcode of the CHERIoT instructions, which this
  // configuration has switched off.
  // ---------------------------------------------------------------------
  PROBES_BEGIN
  .irp op, 0x01, 0x02, 0x06, 0x07, 0x09, 0x0a, 0x0b, 0x0e, 0x0f, 0x10, 0x11, \
           0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x1a, 0x1d, 0x1e, 0x1f
  P32 (\op << 2) | 3
  P32 0xffffff80 | (\op << 2) | 3
  .endr
  PROBES_END

  // ---------------------------------------------------------------------
  // Privileged instructions
  //
  // ecall is 0x000 in bits 31 to 20, ebreak 0x001, mret 0x302, wfi 0x105;
  // the registers are x0.
  // ---------------------------------------------------------------------
  PROBES_BEGIN
  .irp code, 0x002, 0x004, 0x008, 0x010, 0x020, 0x040, 0x080, 0x100, 0x200, 0x400, 0x800, \
             0x003, 0x005, 0x009, 0x011, 0x021, 0x041, 0x081, 0x101, 0x201, 0x401, 0x801, \
             0x303, 0x300, 0x306, 0x30a, 0x312, 0x322, 0x342, 0x382, 0x202, 0x102, 0x702, \
             0xb02, 0x104, 0x107, 0x10d, 0x115, 0x125, 0x145, 0x185, 0x305, 0x505, 0x905
  P32 ENC_I(\code, 0, 0, 0, 0x73)
  .endr
  .irp reg, 1, 2, 4, 8, 16
  P32 ENC_I(0x000, 0, 0, \reg, 0x73)
  P32 ENC_I(0x000, \reg, 0, 0, 0x73)
  P32 ENC_I(0x001, 0, 0, \reg, 0x73)
  P32 ENC_I(0x001, \reg, 0, 0, 0x73)
  P32 ENC_I(0x302, 0, 0, \reg, 0x73)
  P32 ENC_I(0x302, \reg, 0, 0, 0x73)
  P32 ENC_I(0x105, 0, 0, \reg, 0x73)
  P32 ENC_I(0x105, \reg, 0, 0, 0x73)
  .endr
  // The function code between the two groups of CSR instructions.
  P32 ENC_I(0x340, 10, 4, 14, 0x73)
  P32 ENC_I(0x300, 0, 4, 0, 0x73)
  PROBES_END
  jal  t0, stl_decode_end
STL_PART_END(DECODE, decode, 0)

STL_PART_BEGIN(DECODE, decode, 1)
  jal  t0, stl_decode_begin

  // ---------------------------------------------------------------------
  // Function codes
  // ---------------------------------------------------------------------
  PROBES_BEGIN
  // Register-register operations have the function codes 0x00, 0x20 (sub
  // and sra only) and 0x01 (multiply and divide) in bits 31 to 25.
  .irp f3, 1, 2, 3 UNLESS_BITMANIP(, 4, 6, 7)
  P32 ENC_R(0x20, 11, 12, \f3, 13, 0x33)
  .endr
  .irp f7, 0x02, 0x04, 0x08, 0x10, 0x40, 0x03, 0x05, 0x09, 0x11, 0x41, \
           0x21, 0x22, 0x24, 0x28, 0x30, 0x60
  P32 ENC_R(\f7, 21, 10, 0, 14, 0x33)
  .if IS_BITMANIP_5(\f7) == 0
  P32 ENC_R(\f7, 10, 21, 5, 17, 0x33)
  .endif
  .endr
  .irp f3, 0, 1, 2, 3, 4, 5, 6, 7
  P32 ENC_R(0x7f, 31, 31, \f3, 31, 0x33)
  .endr
  // Shifts by a constant: bits 31 to 25 are 0, or 0x20 for srai.
  .irp f7, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x7f
  P32 ENC_R(\f7, 5, 11, 1, 12, 0x13)
  .endr
  .irp f7, 0x01, 0x02, 0x04, 0x08, 0x10, 0x40, 0x21, 0x22, 0x24, 0x28, 0x30, 0x60, 0x7f
  .if IS_BITMANIP_5I(\f7) == 0
  P32 ENC_R(\f7, 26, 13, 5, 14, 0x13)
  .endif
  .endr
#ifdef STL_CFG_BITMANIP
  // Next to the instructions of bit manipulation: register-register ones, then
  // those with a constant or with one operand.
  .macro NO_R f7, f3
  P32 ENC_R(\f7, 21, 10, \f3, 14, 0x33)
  .endm
  .macro NO_I imm, f3
  P32 ENC_I(\imm, 21, \f3, 10, 0x13)
  .endm
  .irp f7, 0x16, 0x25, 0x70
  NO_R \f7, 1
  .endr
  .irp f7, 0x11, 0x15, 0x16, 0x18, 0x30
  NO_R \f7, 2
  .endr
  .irp f7, 0x04, 0x14
  NO_R \f7, 3
  NO_R \f7, 6
  .endr
  .irp f7, 0x15, 0x18, 0x24
  NO_R \f7, 4
  .endr
  NO_R 0x34, 5
  NO_R 0x06, 7
  NO_R 0x24, 7
  .irp imm, 0x087, 0x08b, 0x08e, 0x09f, 0x2a0, 0x603, 0x606, 0x608, 0x88f
  NO_I \imm, 1
  .endr
  .irp imm, 0x283, 0x285, 0x297, 0x298, 0x2a7, 0x387, 0x4a0, 0x688, 0x690, 0x699, 0x69a, 0x69c, 0x6b8
  NO_I \imm, 5
  .endr
#ifndef STL_CFG_BITMANIP_FULL
  // What only RV32BFull has.
  .irp f3, 1, 2, 3                 // clmul, clmulr, clmulh
  NO_R 0x05, \f3
  .endr
  NO_R 0x04, 4                     // pack; with x0 it would be zext.h
  NO_R 0x04, 7                     // packh
  NO_R 0x14, 2                     // xperm4
  NO_R 0x14, 4                     // xperm8
  NO_I 0x687, 5                    // brev8
  NO_I 0x08f, 1                    // zip
  NO_I 0x08f, 5                    // unzip
#endif
#endif
  // Loads: no 64-bit ones. Stores: three widths. Branches: six conditions.
  // jalr: one form. fence and fence.i are all there is in their opcode.
  .irp f3, 3, 6, 7
  NO_F3 0x03, \f3
  .endr
  .irp f3, 3, 4, 5, 6, 7
  NO_F3 0x23, \f3
  .endr
  .irp f3, 2, 3
  NO_F3 0x63, \f3
  .endr
  .irp f3, 1, 2, 3, 4, 5, 6, 7
  NO_F3 0x67, \f3
  .endr
  .irp f3, 2, 3, 4, 5, 6, 7
  NO_F3 0x0f, \f3
  .endr
  PROBES_END
  jal  t0, stl_decode_end
STL_PART_END(DECODE, decode, 1)

STL_PART_BEGIN(DECODE, decode, 2)
  jal  t0, stl_decode_begin

  // ---------------------------------------------------------------------
  // Control and status registers
  //
  // The addresses that differ in one bit from a register this configuration
  // has, here those below 0x7d0. Where the registers come as a block of 32, four of the block stand
  // for it.
  // ---------------------------------------------------------------------
  PROBES_BEGIN
  .irp csr, \
    0x100, 0x101, 0x104, 0x105, 0x106, 0x10a, 0x110, 0x11a, 0x120, 0x123, 0x12a, 0x135, \
    0x13f, 0x140, 0x141, 0x142, 0x143, 0x144, 0x200, 0x201, 0x204, 0x205, 0x206, 0x20a, \
    0x210, 0x21a, 0x220, 0x223, 0x22a, 0x235, 0x23f, 0x240, 0x241, 0x242, 0x243, 0x244, \
    0x302, 0x303, 0x307, 0x308, 0x309, 0x30b, 0x30c, 0x30d, 0x30e, 0x311, 0x312, 0x314, \
    0x315, 0x316, 0x318, 0x31b, 0x31e, 0x31f, 0x321, 0x322, 0x345, 0x346, 0x347, 0x348, \
    0x349, 0x34a, 0x34b, 0x34c, 0x350, 0x351, 0x352, 0x353, 0x354, 0x35a, 0x360, 0x361, \
    0x362, 0x363, 0x364, 0x36a, 0x375, 0x37f, 0x380, 0x381, 0x382, 0x384, 0x385, 0x386, \
    0x38a, 0x390, 0x395, 0x39a, 0x39f UNLESS_PMP(, 0x3a0, 0x3a3), 0x3aa \
    UNLESS_PMP(, 0x3b5, 0x3bf), 0x3c0, 0x3c1, \
    0x3c2, 0x3c3, 0x3c4, 0x400, 0x402, 0x40a, 0x415, 0x41f, 0x480, 0x482, 0x48a, 0x495, \
    0x49f, 0x5c0, 0x5c1, 0x6c0, 0x6c1, 0x700, 0x701, 0x704, 0x705, 0x706, 0x70a, 0x710, \
    0x711, 0x712, 0x713, 0x714, 0x715, 0x71a, 0x720, 0x723, 0x72a, 0x735, 0x73f, 0x740, \
    0x741, 0x742, 0x743, 0x744, 0x780, 0x781, 0x7c2, 0x7c3, 0x7c4, 0x7c5, 0x7c8, 0x7c9
  csrr a5, \csr
  .endr
  PROBES_END
  jal  t0, stl_decode_end
STL_PART_END(DECODE, decode, 2)

STL_PART_BEGIN(DECODE, decode, 3)
  jal  t0, stl_decode_begin

  PROBES_BEGIN
  .irp csr, \
    0x7d0, 0x7d1, 0x7e0, 0x7e1, 0x800, 0x802, 0x80a, 0x815, 0x81f, 0x880, 0x882, 0x88a, \
    0x895, 0x89f, 0x900, 0x902, 0x90a, 0x915, 0x91f, 0x980, 0x982, 0x98a, 0x995, 0x99f, \
    0xa00, 0xa02, 0xa0a, 0xa15, 0xa1f, 0xa80, 0xa82, 0xa8a, 0xa95, 0xa9f, 0xb01, 0xb20, \
    0xb22, 0xb23, 0xb2a, 0xb35, 0xb3f, 0xb40, 0xb41, 0xb42, 0xb43, 0xb44, 0xb4a, 0xb55, \
    0xb5f, 0xb81, 0xba0, 0xba2, 0xbaa, 0xbb5, 0xbbf, 0xbc0, 0xbc2, 0xbca, 0xbd5, 0xbdf, \
    0xc01, 0xc20, 0xc22, 0xc2a, 0xc35, 0xc3f, 0xc40, 0xc42, 0xc4a, 0xc55, 0xc5f, 0xc81, \
    0xca0, 0xca2, 0xcaa, 0xcb5, 0xcbf, 0xcc0, 0xcc2, 0xcca, 0xcd5, 0xcdf, 0xd00, 0xd02, \
    0xd0a, 0xd11, 0xd12, 0xd13, 0xd14, 0xd15, 0xd1f, 0xd80, 0xd82, 0xd8a, 0xd95, 0xd9f, \
    0xe00, 0xe02, 0xe0a, 0xe11, 0xe12, 0xe13, 0xe14, 0xe15, 0xe1f, 0xe80, 0xe82, 0xe8a, \
    0xe95, 0xe9f, 0xf00, 0xf01, 0xf02, 0xf03, 0xf04, 0xf05, 0xf0a, 0xf10, 0xf16, 0xf17, \
    0xf19, 0xf1a, 0xf1b, 0xf1c, 0xf1d, 0xf1f, 0xf31, 0xf32, 0xf33, 0xf34, 0xf35, 0xf51, \
    0xf52, 0xf53, 0xf54, 0xf55, 0xf80, 0xf82, 0xf8a, 0xf91, 0xf92, 0xf93, 0xf94, 0xf95, \
    0xf9f, 0xfc0, 0xfc1
  csrr a5, \csr
  .endr
  PROBES_END
  jal  t0, stl_decode_end
STL_PART_END(DECODE, decode, 3)

STL_PART_BEGIN(DECODE, decode, 4)
  jal  t0, stl_decode_begin

  // ---------------------------------------------------------------------
  // 16-bit encodings
  // ---------------------------------------------------------------------
  PROBES_BEGIN
  // Bits 1 and 0 are 00: 16 bits of zeros and c.addi4spn with no constant;
  // then the loads and stores of floating point and of the Zcb extension.
  .irp half, 0x0000, 0x001c, \
             0x2000, 0x3ffc, 0x6000, 0x7ffc, 0xa000, 0xbffc, 0xe000, 0xfffc \
             UNLESS_ZCB(, 0x8000, 0x8400, 0x8440, 0x8800, 0x8c00), 0x8c40, 0x9ffc
  P16 \half
  .endr
  // 01: c.lui and c.addi16sp with no constant, shifts by 32 and more, the
  // 64-bit operations and those of Zcb.
  .irp half, 0x6081, 0x6f81, 0x6101, \
             0x9001, 0x907d, 0x9401, 0x947d, \
             0x9c01, 0x9c21 UNLESS_ZCB(, 0x9c41, 0x9c61), 0x9f9d, 0x9fbd \
             UNLESS_ZCB(, 0x9fdd), 0x9ffd \
             UNLESS_ZCB_ZBB(, 0x9c65, 0x9c69, 0x9c6d), 0x9c71 UNLESS_ZCB(, 0x9c75)
  P16 \half
  .endr
  // 10: c.slli by 32 and more, c.lwsp to x0, c.jr to x0, floating point,
  // and the push and pop instructions of Zcmp.
  .irp half, 0x1002, 0x1ffe, 0x4002, 0x507e, 0x8002, \
             0x2002, 0x3ffe, 0x6002, 0x7ffe, 0xe002, 0xfffe, \
             0xa002, 0xbffe, 0xb802 \
             UNLESS_ZCMP(, 0xb8f2, 0xba42, 0xbc42, 0xbe42, 0xac22, 0xac62)
  P16 \half
  .endr
#ifdef STL_CFG_ZCMP
  // What Zcmp leaves free: lists of registers below 4, function codes one bit
  // away from those it has, and cm.mvsa01 with the same register twice.
  .irp half, 0xb812, 0xb822, 0xb832, 0xba02, 0xba12, 0xba22, 0xba32, \
             0xbc02, 0xbc12, 0xbc22, 0xbc32, 0xbe02, 0xbe12, 0xbe22, 0xbe32, \
             0xa442, 0xa4e2, 0xa842, 0xa8e2, 0xaa42, 0xb042, 0xb242, 0xb442, 0xb642, \
             0xb942, 0xbb42, 0xbd42, 0xbf42, 0xac02, 0xac42, 0xaf9e, 0xafde, \
             0xac22, 0xaca6, 0xad2a, 0xadae, 0xae32, 0xaeb6, 0xaf3a, 0xafbe
  P16 \half
  .endr
#endif
  PROBES_END

  // ---------------------------------------------------------------------
  // fence and fence.i
  //
  // Both are valid. fence does nothing in a core with one hart and no
  // cache; fence.i makes the core fetch what follows once more.
  // ---------------------------------------------------------------------
  li   a4, 0x61
  .word 0x0000000f                 // fence, no fields
  SIG_ACC a0, a4, a1
  li   a4, 0x62
  .word 0x0ff0000f                 // fence iorw, iorw
  SIG_ACC a0, a4, a1
  li   a4, 0x63
  .word 0x0000100f                 // fence.i
  SIG_ACC a0, a4, a1
  li   a4, 0x64
  .word 0x0000100f
  .word 0x0000100f                 // and one right behind the other
  SIG_ACC a0, a4, a1

  // ---------------------------------------------------------------------
  // Not counted
  //
  // minstret counts the instructions that are completed. One that traps is
  // not: over a row of them the counter advances by the instructions of the
  // handler and by nothing else.
  // ---------------------------------------------------------------------
  csrrsi t0, mcountinhibit, 4      // t0: mcountinhibit as it was
  csrr t1, minstret
  csrr t2, minstreth
  csrw minstret, zero
  csrw minstreth, zero
  PROBES_BEGIN
  csrci mcountinhibit, 4
  P32 0x00000073                   // ecall
  P32 0x00100073                   // ebreak
  P32 0x00000000                   // not an instruction
  P16 0x0000                       // nor that, in 16 bits
  P16 0x9002                       // c.ebreak
#ifdef STL_CFG_PMP
  P32 ENC_I(0x5c0, 0, 2, 15, 0x73) // a register that does not exist
#else
  P32 ENC_I(0x3a0, 0, 2, 15, 0x73) // a register that does not exist
#endif
  P32 ENC_I(0xf11, 0, 1, 0, 0x73)  // a write to a read-only register
  PROBES_END
  csrsi mcountinhibit, 4
  csrr a4, minstret
  SIG_ACC a0, a4, a1
  csrw minstret, t1
  csrw minstreth, t2
  csrw mcountinhibit, t0
  jal  t0, stl_decode_end
STL_PART_END(DECODE, decode, 4)
