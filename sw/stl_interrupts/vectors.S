// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "stl_tb.h"

  .option norvc

// Ibex takes an exception at mtvec and interrupt n at mtvec + 4n, and mtvec is
// a multiple of 256. Interrupt 7 is the one of the timer.
  .section .text
  .balign 256
  .globl vectors
vectors:
  .rept 7
  j    unexpected
  .endr
  j    on_timer
  .rept 24
  j    unexpected
  .endr

unexpected:
  li   t0, STL_CTRL_BASE
  csrr t1, mcause
  sw   t1, STL_REG_SIGNATURE(t0)
  li   t1, STL_STATUS_TRAP
  sw   t1, STL_REG_STATUS(t0)
1:
  j    1b
