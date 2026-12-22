// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// One half of the register file test. Included twice by stl_regfile.S, with:
//   RUT_UP, RUT_DOWN   the registers under test, in ascending and descending order
//   SIG                signature register
//   T0, T1, PAT        working registers; T0 is the link register of STEP
//   STEP               the routine with a step of the signature
// None of the working registers may be under test.

  li   PAT, -1

  // March C-:  up(w0); up(r0,w1); up(r1,w0); down(r0,w1); down(r1,w0); up(r0)
  .irp r, RUT_UP
  add  \r, zero, zero
  .endr

  .irp r, RUT_UP
  RF_READ \r, SIG, T0, STEP
  add  \r, zero, PAT
  .endr

  .irp r, RUT_UP
  RF_READ \r, SIG, T0, STEP
  add  \r, zero, zero
  .endr

  .irp r, RUT_DOWN
  RF_READ \r, SIG, T0, STEP
  add  \r, zero, PAT
  .endr

  .irp r, RUT_DOWN
  RF_READ \r, SIG, T0, STEP
  add  \r, zero, zero
  .endr

  .irp r, RUT_UP
  RF_READ \r, SIG, T0, STEP
  .endr

  // A value of its own in every register, then its complement: a read mux
  // that selects the wrong register returns the wrong value either way.
  li   PAT, 0x9e3779b9
  li   T0, 0x7f4a7c15
  .irp r, RUT_UP
  add  T0, T0, PAT
  addi \r, T0, 0
  .endr

  .irp r, RUT_UP
  RF_READ \r, SIG, T0, STEP
  .endr

  .irp r, RUT_UP
  xori \r, \r, -1
  .endr

  .irp r, RUT_DOWN
  RF_READ \r, SIG, T0, STEP
  .endr
