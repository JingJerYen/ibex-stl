# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Show which tools the flow would use, and whether they will do.

`make check-tools` runs this. The check is that of faultgrade, with what the
library and Ibex need added to it. The versions are compared with those the
figures in doc/ were made with.
"""

import argparse
import sys
from pathlib import Path

from faultgrade import tools
from faultgrade.tools import FLOW, Problem, found, run

# What the figures in doc/ were made with, besides the versions of faultgrade.
TESTED = {"Ibex": "743aa1ac58a2", "RISC-V GCC": "15.2.0"}


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--ibex-root", type=Path, required=True)
    p.add_argument("--build", type=Path, required=True)
    p.add_argument("--cross", default="riscv64-unknown-elf-")
    args = p.parse_args()

    # Each check returns the version and where the tool is, or raises Problem.

    def check_pyyaml(tmp):
        try:
            import yaml
        except ImportError as e:
            raise Problem("cannot be imported (%s); pip install PyYAML" % e)
        return yaml.__version__, str(Path(yaml.__file__).parent)

    def check_ibex(tmp):
        if not (args.ibex_root / "rtl/ibex_top.sv").is_file():
            raise Problem("no Ibex sources in %s; set IBEX_ROOT" % args.ibex_root)
        try:
            commit = run("git", "-C", args.ibex_root, "rev-parse", "HEAD").strip()[:12]
            if run("git", "-C", args.ibex_root, "status", "--porcelain", "-uno", "rtl",
                   "vendor").strip():
                commit += " with changes"
        except Problem:
            commit = "?"
        return commit, str(args.ibex_root)

    def check_gcc(tmp):
        path = found(args.cross + "gcc")
        for tool in ("ar", "objcopy", "objdump"):
            found(args.cross + tool)
        (tmp / "t.c").write_text("#include <stdint.h>\nint32_t t(int32_t a) { return a * 3; }\n")
        run(path, "-march=rv32imc_zicsr", "-mabi=ilp32", "-ffreestanding", "-c",
            "-o", tmp / "t.o", tmp / "t.c")
        return run(path, "-dumpfullversion").strip(), path

    failed = tools.main([("PyYAML", check_pyyaml, FLOW), ("Ibex", check_ibex, FLOW),
                         ("RISC-V GCC", check_gcc, FLOW)], TESTED)
    print("Built in %s. Paths can be set in local.mk, see local.mk.example." % args.build)
    return failed


if __name__ == "__main__":
    sys.exit(main())
