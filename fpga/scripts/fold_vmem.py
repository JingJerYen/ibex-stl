#!/usr/bin/env python3
# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The program as the initial contents of the FPGA system's RAM.

A program linked with sw/common/link.ld is laid out for 1 MiB of RAM: most of
it at the bottom, .stl_far and the stack at the very top. The RAM of the FPGA
system (fpga/rtl/stl_fpga_soc.sv) is smaller, and its last 4 KiB appear at the
top of that 1 MiB. This writes the binary image as the words of that RAM, one
on each line, and fails if the program has anything in between.
"""

import argparse
import sys

REGION = 1 << 20  # what the linker script takes the RAM to be
TOP = 1 << 12     # the piece of the RAM that is seen at the top of the region


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("bin", help="the program, from objcopy -O binary")
    ap.add_argument("vmem", help="the file to write, for $readmemh")
    ap.add_argument("--addr-width", type=int, default=14,
                    help="RamAddrW of the system: the RAM has 2**this words")
    args = ap.parse_args()

    size = 4 << args.addr_width
    with open(args.bin, "rb") as f:
        image = f.read()
    if len(image) > REGION:
        sys.exit(f"error: {args.bin} is longer than the {REGION:#x} bytes it is linked for")
    image += bytes(REGION - len(image))

    bottom, between, top = image[:size - TOP], image[size - TOP:REGION - TOP], image[REGION - TOP:]
    if any(between):
        last = max(i for i, b in enumerate(between) if b) + size - TOP
        sys.exit(f"error: the program has something at offset {last:#x}, and the RAM has only "
                 f"{size - TOP:#x} bytes at the bottom; give the system a larger --addr-width")

    ram = bottom + top
    with open(args.vmem, "w") as f:
        for i in range(0, size, 4):
            f.write(f"{int.from_bytes(ram[i:i + 4], 'little'):08x}\n")
    used = len(bottom.rstrip(b"\0"))
    print(f"{args.vmem}: {used:,} of {size - TOP:,} bytes at the bottom of the RAM used")
    return 0


if __name__ == "__main__":
    sys.exit(main())
