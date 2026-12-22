// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Start-up code of the program for the FPGA. It is sw/common/crt0.S, with
// one difference: a trap nobody asked for is handed to stl_fpga_trap(), which
// has a UART to say what it was.

#include "stl_tb.h"

// Ibex starts at boot address + 0x80 and takes every trap through the vector
// table at the boot address: exceptions at entry 0, interrupt n at entry n.
  .section .vectors, "ax"
  .option push
  .option norvc
  .rept 32
  j trap_entry
  .endr
  j _start
  .option pop

  .section .text.start, "ax"
  .globl _start
_start:
  li x1, 0
  li x3, 0
  li x4, 0
  li x5, 0
  li x6, 0
  li x7, 0
  li x8, 0
  li x9, 0
  li x10, 0
  li x11, 0
  li x12, 0
  li x13, 0
  li x14, 0
  li x15, 0
  li x16, 0
  li x17, 0
  li x18, 0
  li x19, 0
  li x20, 0
  li x21, 0
  li x22, 0
  li x23, 0
  li x24, 0
  li x25, 0
  li x26, 0
  li x27, 0
  li x28, 0
  li x29, 0
  li x30, 0
  li x31, 0
  la sp, _stack_top

// clear bss
  la t0, _bss_start
  la t1, _bss_end
1:
  bgeu t0, t1, 2f
  sw zero, 0(t0)
  addi t0, t0, 4
  j 1b
2:
  call main
  // main does not return.
3:
  j 3b

// A trap nobody asked for. The part that ran may have left anything in the
// stack pointer.
trap_entry:
  la sp, _stack_top
  csrr a0, mcause
  csrr a1, mepc
  csrr a2, mtval
  call stl_fpga_trap
4:
  j 4b
