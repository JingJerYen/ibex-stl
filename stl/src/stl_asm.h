// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Assembly helpers shared by the tests.
//
// Rules for a part, so that its signature is the same wherever it is linked
// and whoever assembles it:
//   - Only results of the instructions under test go into the signature:
//     no addresses, no return addresses, nothing that depends on how long
//     something took. Where an address is the result, its difference to the
//     address it should be goes in, which is 0.
//   - `.option norvc` throughout. The assembler otherwise picks 16-bit
//     encodings by itself; a compressed instruction that is meant to be
//     tested is written as one (c.addi and so on).

#ifndef STL_ASM_H_
#define STL_ASM_H_

#include "stl.h"

#ifndef STL_GENERATE_EXPECTED
#include "stl_expected.h"
#endif

// Fold a value into a signature: one step of a 32-bit MISR with the primitive
// polynomial x^32 + x^7 + x^5 + x^3 + x^2 + x + 1.
//
//   sig = (sig << 1) ^ (sig[31] ? 0xaf : 0) ^ val
//
// A plain rotate-and-xor would be cheaper, but it repeats every 32 steps: the
// same wrong bit folded in twice, 32 steps apart, cancels itself. A march over
// 16 registers with two reads each is exactly 32 steps long, and such faults
// did slip through. With a primitive polynomial the period is 2^32 - 1.
.macro SIG_ACC sig, val, tmp
  srai \tmp, \sig, 31
  andi \tmp, \tmp, 0xaf
  slli \sig, \sig, 1
  xor  \sig, \sig, \tmp
  xor  \sig, \sig, \val
.endm

// First thing in a part: mark the flow counter. Uses t0-t2.
.macro STL_ENTER id
  la   t0, stl_flow
  lw   t1, 0(t0)
  li   t2, STL_FLOW_ENTER(\id)
  add  t1, t1, t2
  sw   t1, 0(t0)
.endm

// Last thing in a part, with the signature in a0: turn it into the return
// value, mark the flow counter and return. Uses t0-t2.
//
// The return value is the signature XORed with the expected one. When the
// library is built to find the expected values (STL_GENERATE_EXPECTED), the
// signature is returned as it is.
.macro STL_RETURN id, expected
#ifndef STL_GENERATE_EXPECTED
  li   t0, \expected
  xor  a0, a0, t0
#endif
  la   t0, stl_flow
  lw   t1, 0(t0)
  li   t2, STL_FLOW_EXIT(\id)
  add  t1, t1, t2
  sw   t1, 0(t0)
  ret
.endm

// Part `n` of a test is what stands between these two, for example
// STL_PART_BEGIN(ALU, alu, 3) and STL_PART_END(ALU, alu, 3): the function
// stl_alu_3, with STL_PART(ALU, 3) for its number and STL_EXPECTED_ALU_3 for
// its signature.
#define STL_PART_BEGIN(TEST, test, n)      \
  .globl stl_##test##_##n;                 \
  .type stl_##test##_##n, @function;       \
  stl_##test##_##n:                        \
  STL_ENTER STL_PART(TEST, n)
#define STL_PART_END(TEST, test, n)                          \
  STL_RETURN STL_PART(TEST, n), STL_EXPECTED_##TEST##_##n;   \
  .size stl_##test##_##n, . - stl_##test##_##n

#endif  // STL_ASM_H_
