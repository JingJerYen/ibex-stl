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
  /* The software test library has two sections of its own.
   *
   * .stl_data is all the memory its tests write to. It needs no initial
   * value and can be anywhere. The two symbols are for the check of the
   * library (sw/stl_check), not for the library.
   *
   * .stl_far is a little code and a few constants, read and never written,
   * that the library wants far from the rest of itself: jumping there and
   * loading from there uses the high bits of the program counter and of the
   * data address. Here it is the last STL_FAR_SIZE bytes of the RAM, where
   * the address bits below the RAM's size are 1, while the high ones of them
   * are 0 where the rest of the library is. The stack starts below it, and
   * everything in between stays in one piece. */
  .stl_data (NOLOAD) : ALIGN(4) {
    _stl_data_start = .;
    KEEP(*(.stl_data))
    . = ALIGN(4);
    _stl_data_end = .;
  } > ram
  STL_FAR_SIZE = 0x100;
  .stl_far ORIGIN(ram) + LENGTH(ram) - STL_FAR_SIZE : { KEEP(*(.stl_far)) KEEP(*(.stl_far.z)) } > ram
  ASSERT(SIZEOF(.stl_far) <= STL_FAR_SIZE, ".stl_far does not fit in STL_FAR_SIZE")
  _stack_top = ADDR(.stl_far);
}
