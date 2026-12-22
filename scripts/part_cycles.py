#!/usr/bin/env python3
# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""How many cycles each part of the library takes, from the log of a run.

An application holds its interrupts off for as long as a part runs. With --max
this fails if a part takes longer than that.

With --monitor it prints the parameters of extra/stl_monitor.sv that say which
parts there are.
"""

import argparse
import re
import sys


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("log", help="what the fault-free simulator printed for sw/stl")
    ap.add_argument("--ids", required=True, help="header with the STL_ID_<NAME> numbers")
    ap.add_argument("--max", type=int, help="the most cycles a part may take")
    ap.add_argument("--monitor", action="store_true", help="print parameters for the monitor")
    ap.add_argument("--list", action="store_true", help="print every part, not only the longest")
    args = ap.parse_args()

    with open(args.ids) as f:
        names = {int(n): name.lower()
                 for name, n in re.findall(r"#define STL_ID_(\w+)\s+(\d+)", f.read())}
    with open(args.log) as f:
        log = f.read()
    # The time between two reports: the part, and the few instructions of the
    # caller around it; for the first part, the start-up code.
    cycles, before = [], 0
    reports = re.findall(r"^FG TEST cycle=(\d+) test=(\d+)", log, re.M)
    for at, t in reports:
        cycles.append((f"stl_{names[int(t) >> 8]}_{int(t) & 0xff}", int(at) - before))
        before = int(at)
    if not cycles:
        sys.exit(f"error: {args.log} is not the log of a run of the library")

    if args.monitor:
        # A packed array is written from its last element to the first.
        ids = [f"32'h{int(t):04x}" for _, t in reversed(reports)]
        rows = ",\n".join("  " + ", ".join(ids[i:i + 8]) for i in range(0, len(ids), 8))
        between = [n for _, n in cycles]
        print(f"// from {min(between)} to {max(between)} cycles between two reports\n"
              f"localparam int unsigned NumTests = {len(ids)};\n"
              f"localparam logic [NumTests-1:0][31:0] TestIds = {{\n{rows}\n}};")
        return 0

    if args.list:
        for name, n in cycles:
            print(f"{name:<18} {n:>7,}")
    name, most = max(cycles, key=lambda c: c[1])
    print(f"{len(cycles)} parts, {sum(n for _, n in cycles):,} cycles; the longest is {name} "
          f"with {most:,}")
    if args.max and most > args.max:
        for name, n in cycles:
            if n > args.max:
                print(f"error: {name} takes {n:,} cycles, more than {args.max:,}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
