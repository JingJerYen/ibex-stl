// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Register file test.
//
//   uint32_t stl_regfile_0(void);   STL_PASS, or what differs in the signature
//
// The register file is treated as a small memory with one write port and two
// read ports. It gets a March C- over the data backgrounds all-zeros/all-ones,
// which covers stuck bits and the write decoder, followed by a pass that
// gives every register a value of its own, which covers the two read muxes.
// Every read is made twice, once through each read port (as rs1, as rs2).
//
// A test cannot run without registers of its own, so it is done in two
// halves: x16-x31 are tested with x10-x15 as working registers, then x1-x15
// with x28-x31. That includes ra, sp, gp and tp, which are saved to memory
// first along with the callee-saved registers, in a block of the test's own:
// it does not use the stack. The caller must keep interrupts off.

#include "stl_asm.h"

  // Compressed instructions would pick the read port for us.
  .option norvc

// Fold a register into the signature through both read ports, with one step
// of the MISR for the two reads: the first value is in the signature before
// the step and the second after it, so the same wrong value from both ports
// does not cancel itself (x * e + e is 0 only for e = 0).
//
// The step is a routine, one for each half of the test since each has working
// registers of its own. `link` takes the return address; it is one of them.
.macro RF_READ reg, sig, link, step
  xor  \sig, \reg, \sig     // read as rs1
  jal  \link, \step
  xor  \sig, \sig, \reg     // read as rs2
.endm

// One step of the MISR of SIG_ACC, without a value.
.macro RF_STEP name, sig, link, tmp
\name:
  srai \tmp, \sig, 31
  andi \tmp, \tmp, 0xaf
  slli \sig, \sig, 1
  xor  \sig, \sig, \tmp
  jr   \link
.endm

  .section .stl_data, "aw", @nobits
  .balign 4
stl_regfile_save:
  .space 4 * 16

  .section .text
STL_PART_BEGIN(REGFILE, regfile, 0)

  la   a5, stl_regfile_save
  sw   ra,   0(a5)
  sw   sp,   4(a5)
  sw   gp,   8(a5)
  sw   tp,  12(a5)
  sw   s0,  16(a5)
  sw   s1,  20(a5)
  sw   s2,  24(a5)
  sw   s3,  28(a5)
  sw   s4,  32(a5)
  sw   s5,  36(a5)
  sw   s6,  40(a5)
  sw   s7,  44(a5)
  sw   s8,  48(a5)
  sw   s9,  52(a5)
  sw   s10, 56(a5)
  sw   s11, 60(a5)

  // x0: a write must not stick, and it reads as zero through both ports.
  li   a0, 0
  li   a3, -1
  add  zero, zero, a3
  addi zero, a3, 0
  RF_READ zero, a0, a1, stl_regfile_step_upper

  // Upper half, x16-x31. Signature in a0.
#define RUT_UP   x16, x17, x18, x19, x20, x21, x22, x23, x24, x25, x26, x27, x28, x29, x30, x31
#define RUT_DOWN x31, x30, x29, x28, x27, x26, x25, x24, x23, x22, x21, x20, x19, x18, x17, x16
#define SIG a0
#define T0  a1
#define T1  a2
#define PAT a3
#define STEP stl_regfile_step_upper
#include "stl_regfile_march.inc"
#undef RUT_UP
#undef RUT_DOWN
#undef SIG
#undef T0
#undef T1
#undef PAT
#undef STEP

  // Lower half, x1-x15. Signature moves to x28.
  addi x28, a0, 0
#define RUT_UP   x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14, x15
#define RUT_DOWN x15, x14, x13, x12, x11, x10, x9, x8, x7, x6, x5, x4, x3, x2, x1
#define SIG x28
#define T0  x29
#define T1  x30
#define PAT x31
#define STEP stl_regfile_step_lower
#include "stl_regfile_march.inc"

  la   x29, stl_regfile_save
  lw   ra,   0(x29)
  lw   sp,   4(x29)
  lw   gp,   8(x29)
  lw   tp,  12(x29)
  lw   s0,  16(x29)
  lw   s1,  20(x29)
  lw   s2,  24(x29)
  lw   s3,  28(x29)
  lw   s4,  32(x29)
  lw   s5,  36(x29)
  lw   s6,  40(x29)
  lw   s7,  44(x29)
  lw   s8,  48(x29)
  lw   s9,  52(x29)
  lw   s10, 56(x29)
  lw   s11, 60(x29)
  addi a0, x28, 0
STL_PART_END(REGFILE, regfile, 0)

  RF_STEP stl_regfile_step_upper, a0, a1, a2
  RF_STEP stl_regfile_step_lower, x28, x29, x30
