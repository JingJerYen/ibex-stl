#!/usr/bin/env python3
# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Everything Vivado needs to build the FPGA system, in one directory.

For a machine that has Vivado but neither this repository nor Ibex. The
directory gets the sources of the system, those of Ibex that the simulation
read, the program, the constraints, and vivado/build.tcl with the list of
the sources it reads.

Two things are not copied as they are. tb/stl_core.sv gets the configuration
of the core written into it, where the Makefile passes macros. And the clock
gate is the one lowRISC has for Xilinx parts, a clock buffer with an enable,
in place of the generic latch and gate that the simulation uses.
"""

import argparse
import re
import shutil
import sys
from pathlib import Path

# The packages, in the order of rtl.f: Vivado reads the files in the order
# given and wants a package before what imports it.
PACKAGES = ["prim_util_pkg.sv", "prim_mubi_pkg.sv", "prim_secded_pkg.sv", "prim_count_pkg.sv",
            "prim_cipher_pkg.sv", "prim_ram_1p_pkg.sv", "ibex_pkg.sv", "ibex_cheriot_pkg.sv"]

GATE = "vendor/lowrisc_ip/ip/prim_{}/rtl/prim_clock_gating.sv"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("out", type=Path,
                    help="the directory to write; one that is there is only replaced if it "
                         "is a package written before")
    ap.add_argument("--ibex-root", type=Path, required=True)
    ap.add_argument("--deps", type=Path, required=True,
                    help="the file in which Verilator lists what it read (V<top>__ver.d)")
    ap.add_argument("--define", action="append", default=[], metavar="NAME=VALUE",
                    help="a macro of the core's configuration, for tb/stl_core.sv")
    ap.add_argument("--file", action="append", default=[], type=Path,
                    help="a file to copy as it is: the program, the constraints, ...")
    args = ap.parse_args()

    ibex = args.ibex_root.resolve()
    here = Path(__file__).resolve().parent.parent  # fpga/
    read = [Path(p).resolve() for p in args.deps.read_text().replace("\\\n", " ").split()
            if p.endswith((".sv", ".svh", ".v"))]

    if args.out.exists():
        if not (args.out / "sources.tcl").is_file():
            sys.exit(f"error: {args.out} is there and is not a package written by this script")
        shutil.rmtree(args.out)
    args.out.mkdir(parents=True)
    sv_files, v_files, include_dirs = [], [], []

    # Ibex, with its directories kept: the files include each other by name.
    for src in sorted(set(read)):
        if ibex not in src.parents:
            continue
        rel = src.relative_to(ibex)
        if rel == Path(GATE.format("generic")):
            src, rel = ibex / GATE.format("xilinx"), Path(GATE.format("xilinx"))
        dst = args.out / "ibex" / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(src, dst)
        if rel.suffix == ".svh" or rel.name in ("prim_assert.sv", "prim_flop_macros.sv"):
            # read through `include only
            if f"ibex/{rel.parent.as_posix()}" not in include_dirs:
                include_dirs.append(f"ibex/{rel.parent.as_posix()}")
        else:
            sv_files.append(f"ibex/{rel.as_posix()}")
    missing = [p for p in PACKAGES if not any(f.endswith("/" + p) for f in sv_files)]
    if missing:
        sys.exit(f"error: {args.deps} does not list {', '.join(missing)}")
    sv_files.sort(key=lambda f: PACKAGES.index(Path(f).name) if Path(f).name in PACKAGES
                  else len(PACKAGES))

    # The core as it is integrated, with the configuration written in.
    core = (here.parent / "tb" / "stl_core.sv").read_text()
    for define in args.define:
        name, value = define.split("=", 1)
        core = core.replace(f"`{name})", f"{value})")
    left = re.findall(r"`IBEX_CFG_\w+", core)
    if left:
        sys.exit(f"error: no value for {', '.join(sorted(set(left)))}")
    (args.out / "stl_core.sv").write_text(
        "// tb/stl_core.sv of ibex-stl, with the configuration of the core written in by\n"
        "// fpga/scripts/package.py.\n" + core)
    sv_files.append("stl_core.sv")

    # The system.
    for src in sorted((here / "rtl").iterdir()):
        shutil.copy(src, args.out / src.name)
        (v_files if src.suffix == ".v" else sv_files).append(src.name)
    for src in [here / "vivado" / "build.tcl", here / "cmod_a7.xdc", *args.file]:
        shutil.copy(src, args.out / src.name)

    def tcl_list(name, items):
        return f"set {name} {{\n" + "".join(f"  {i}\n" for i in items) + "}\n"

    (args.out / "sources.tcl").write_text(
        "# Written by fpga/scripts/package.py; read by build.tcl.\n"
        + tcl_list("sv_files", sv_files) + tcl_list("v_files", v_files)
        + tcl_list("include_dirs", include_dirs))
    print(f"{args.out}: {len(sv_files) + len(v_files)} source files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
