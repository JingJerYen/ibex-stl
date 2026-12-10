// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Assembly helpers shared by the test routines.

#ifndef STL_ASM_H_
#define STL_ASM_H_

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

#endif  // STL_ASM_H_
