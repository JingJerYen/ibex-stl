#!/usr/bin/env python3
# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Turn a flat binary into a $readmemh file of 32-bit little-endian words.

A long run of zero words is left out, and the word after it is given its
address: a program with code far from the rest (link.ld) would otherwise be
mostly zeros. The memory it is read into has to start out as zeros.
"""

import sys

MIN_GAP = 16  # zero words in a row that are worth an address line


def main() -> int:
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} IN.bin OUT.vmem", file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as f:
        data = f.read()
    data += b"\0" * (-len(data) % 4)
    words = [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]
    with open(sys.argv[2], "w") as f:
        i = 0
        while i < len(words):
            j = i
            while j < len(words) and words[j] == 0:
                j += 1
            if j - i >= MIN_GAP:
                if j < len(words):
                    f.write(f"@{j:x}\n")
                i = j
                continue
            f.write(f"{words[i]:08x}\n")
            i += 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
