#!/usr/bin/env python3
# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Write what the numbers of the parts stand for, for the reports of faultgrade.

The list is STL_PARTS of a configuration, as the C preprocessor sees it. The
result is a CSV file with the number, the function and the test of every part.
"""

import argparse
import re
import shlex
import subprocess
import sys

SOURCE = """\
#include "stl.h"
#include "stl_config.h"
#define ROW(TEST, test, n) STL_ID_##TEST test n;
STL_PARTS(ROW)
"""


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("out", help="the CSV file")
    ap.add_argument("--cc", required=True, help="C compiler")
    ap.add_argument("-I", dest="include", action="append", default=[],
                    help="where stl.h and stl_config.h are")
    args = ap.parse_args()

    # As for an assembly file, stl.h is nothing but #defines.
    run = subprocess.run([*shlex.split(args.cc), "-E", "-P", "-D__ASSEMBLER__",
                          *(f"-I{d}" for d in args.include), "-x", "c", "-"],
                         input=SOURCE, capture_output=True, text=True)
    parts = re.findall(r"(\d+) (\w+) (\d+);", run.stdout)
    if run.returncode or not parts:
        sys.exit(f"error: cannot read STL_PARTS:\n{run.stderr}")
    with open(args.out, "w") as f:
        f.write("id,name,group\n")
        for test, name, n in parts:
            # STL_PART in stl.h
            f.write(f"{int(test) * 256 + int(n)},stl_{name}_{n},stl_{name}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
