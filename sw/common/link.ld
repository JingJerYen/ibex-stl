/* Copyright ibex-stl contributors.
 * Licensed under the Apache License, Version 2.0, see LICENSE for details.
 * SPDX-License-Identifier: Apache-2.0
 */

OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY {
  ram (rwx) : ORIGIN = 0x00100000, LENGTH = 0x00100000
}

SECTIONS {
  .vectors : { KEEP(*(.vectors)) } > ram
  .text : { *(.text.start) *(.text .text.*) } > ram
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) } > ram
  .data : { *(.data .data.* .sdata .sdata.*) } > ram
  .bss (NOLOAD) : ALIGN(4) {
    _bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4);
    _bss_end = .;
  } > ram
  /* The self-test library's branch test has two pieces of code that it wants
   * far from the rest and from each other: the jumps between them then use
   * the high bits of the program counter and of the jump offset. Here they
   * sit at a third and at two thirds of the RAM, at addresses that have
   * every bit below the RAM's size at 0 in one and at 1 in the other. */
  .stl_far_a 0x00155554 : { KEEP(*(.stl_far_a)) } > ram
  .stl_far_b 0x001aaaa8 : { KEEP(*(.stl_far_b)) } > ram
  _stack_top = ORIGIN(ram) + LENGTH(ram);
}
