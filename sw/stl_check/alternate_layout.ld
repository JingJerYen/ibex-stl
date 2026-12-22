/* Copyright ibex-stl contributors.
 * Licensed under the Apache License, Version 2.0, see LICENSE for details.
 * SPDX-License-Identifier: Apache-2.0
 */

/* Another layout of the testbench's RAM, for one check of the software
 * test library: its signatures must not depend on where it is linked.
 *
 * sw/common/link.ld is the layout the programs have, and the one to look at
 * for what the library needs of a linker script. This one has the same
 * sections in other places: the library's data first, the code in the middle
 * of the RAM, .stl_far not at the end, the stack above it. `make golden`
 * links the library this way as well and wants the same signatures. */

OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY {
  ram (rwx) : ORIGIN = 0x00100000, LENGTH = 0x00100000
}

SECTIONS {
  .vectors : { KEEP(*(.vectors)) } > ram
  .stl_data (NOLOAD) : ALIGN(4) {
    _stl_data_start = .;
    KEEP(*(.stl_data))
    . = ALIGN(4);
    _stl_data_end = .;
  } > ram
  .text ORIGIN(ram) + 0x5a6a6 : { *(.text.start) *(.text .text.*) } > ram
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) } > ram
  .data : { *(.data .data.* .sdata .sdata.*) } > ram
  .bss (NOLOAD) : ALIGN(4) {
    _bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4);
    _bss_end = .;
  } > ram
  STL_FAR_SIZE = 0x100;
  .stl_far ORIGIN(ram) + 0xa5858 : { KEEP(*(.stl_far)) KEEP(*(.stl_far.z)) } > ram
  ASSERT(SIZEOF(.stl_far) <= STL_FAR_SIZE, ".stl_far does not fit in STL_FAR_SIZE")
  _stack_top = ORIGIN(ram) + LENGTH(ram);
}
