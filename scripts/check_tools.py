# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Show which tools the flow would use, and whether they will do.

`make check-tools` runs this. Every tool is started and, where that says more
than its version, given a small job. The versions are compared with those the
figures in doc/ were made with. Another one is no error, but the program or
the netlist it makes may differ, and the figures with them.

It exits with a failure if the flow at RTL level cannot run. What only
`make waive`, the gate-level flow or `make fmeda` need is reported and left at
that.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# What the figures in doc/ were made with.
TESTED = {
    "Ibex": "743aa1ac58a2",
    "Verilator": "5.052",
    "RISC-V GCC": "15.2.0",
    "pyslang": "11.0.0",
    "Yosys": "0.68+138",
    "SAT solver": "2.7.0",
}
MIN_PYTHON = (3, 11)
MIN_VERILATOR = (5, 52)
SECONDS = 60       # for one command


class Problem(Exception):
    pass


def run(*cmd, check=True):
    """The output of a command that, with `check`, has to exit with 0."""
    try:
        done = subprocess.run([str(c) for c in cmd], stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              universal_newlines=True, timeout=SECONDS)
    except OSError:
        raise Problem("cannot run '%s'" % cmd[0])
    except subprocess.TimeoutExpired:
        raise Problem("'%s' gives no answer" % cmd[0])
    if check and done.returncode != 0:
        last = done.stdout.strip().splitlines()[-1:] or ["exit code %d" % done.returncode]
        raise Problem("%s failed: %s" % (Path(str(cmd[0])).name, last[0]))
    return done.stdout


def found(command):
    path = shutil.which(command)
    if not path:
        raise Problem("cannot find '%s'" % command)
    return path


def version(text, pattern=r"\d+(?:\.\d+)+"):
    m = re.search(pattern, text)
    return m.group(0) if m else "?"


# Each check returns the version and where the tool is, or raises Problem.

def check_python(args, tmp):
    if sys.version_info < MIN_PYTHON:
        raise Problem("%s is %d.%d, the flow needs %d.%d or later"
                      % ((sys.executable,) + sys.version_info[:2] + MIN_PYTHON))
    return "%d.%d.%d" % sys.version_info[:3], sys.executable


def check_pyslang(args, tmp):
    try:
        import pyslang
    except ImportError as e:
        raise Problem("cannot be imported (%s); pip install pyslang" % e)
    from importlib import metadata
    return metadata.version("pyslang"), str(Path(pyslang.__file__).parent)


def check_pyyaml(args, tmp):
    try:
        import yaml
    except ImportError as e:
        raise Problem("cannot be imported (%s); pip install PyYAML" % e)
    return yaml.__version__, str(Path(yaml.__file__).parent)


def check_openpyxl(args, tmp):
    try:
        import openpyxl
    except ImportError as e:
        raise Problem("cannot be imported (%s); pip install openpyxl" % e)
    return openpyxl.__version__, str(Path(openpyxl.__file__).parent)


def check_ibex(args, tmp):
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


def check_verilator(args, tmp):
    path = found(args.verilator)
    have = version(run(path, "--version"))
    if tuple(int(n) for n in have.split(".")[:2]) < MIN_VERILATOR:
        raise Problem("%s is %s, the flow needs %d.%03d or later"
                      % ((path, have) + MIN_VERILATOR))
    return have, path


def check_cxx(args, tmp):
    # Verilator's makefile names the compiler it was installed with, and the
    # cache it puts in front of it, if any.
    root = run(found(args.verilator), "--getenv", "VERILATOR_ROOT").strip()
    makefile = (Path(root) / "include/verilated.mk").read_text()
    m = re.search(r"^CXX = *(\S+)", makefile, re.M)
    path = found(m.group(1) if m else "g++")
    m = re.search(r"^OBJCACHE \?= *(\S+)", makefile, re.M)
    cache = os.environ.get("OBJCACHE", m.group(1) if m else "").split()
    if cache and not shutil.which(cache[0]):
        raise Problem("Verilator compiles with '%s', which is not there; install it or set "
                      "OBJCACHE= in the environment" % cache[0])
    (tmp / "t.cpp").write_text("#include <string_view>\nint main() { return 0; }\n")
    run(path, "-std=c++17", "-o", tmp / "t", tmp / "t.cpp")
    return version(run(path, "--version")), path


def check_gcc(args, tmp):
    path = found(args.cross + "gcc")
    for tool in ("ar", "objcopy", "objdump"):
        found(args.cross + tool)
    (tmp / "t.c").write_text("#include <stdint.h>\nint32_t t(int32_t a) { return a * 3; }\n")
    run(path, "-march=rv32imc_zicsr", "-mabi=ilp32", "-ffreestanding", "-c",
        "-o", tmp / "t.o", tmp / "t.c")
    return run(path, "-dumpfullversion").strip(), path


def config(args):
    if sys.version_info < MIN_PYTHON:
        raise Problem("not checked, Python is too old")
    sys.path.insert(0, str(ROOT / "flow"))
    from stlflow import config as stlconfig
    return stlconfig, stlconfig.load(ROOT / "stl.toml", args.build, args.ibex_root)


def check_yosys(args, tmp):
    path = found(config(args)[1].yosys)
    have = version(run(path, "-V"), r"\d+\.\d+(?:\+\d+)?")
    (tmp / "t.sv").write_text("module t(input logic a, b, output logic c);\n"
                              "  assign c = a ^ b;\nendmodule\n")
    try:
        run(path, "-q", "-p", "read_slang %s" % (tmp / "t.sv"))
    except Problem as e:
        raise Problem("%s has no working slang frontend (%s)" % (path, e))
    run(path, "-q", "-p", "read_slang %s; synth -top t; abc -g AND" % (tmp / "t.sv"))
    # It says where the models of the gates are; the gate-level flow asks it.
    where = run(found(str(Path(path).with_name("yosys-config"))), "--datdir").strip()
    if not (Path(where) / "simcells.v").is_file():
        raise Problem("there is no simcells.v in '%s'" % where)
    return have, path


def check_solver(args, tmp):
    stlconfig, cfg = config(args)
    try:
        command = stlconfig.find_solver(cfg.solver, cfg.yosys)
    except RuntimeError:
        raise Problem("cannot find '%s'" % cfg.solver.split()[0])
    # A solver says 10 or 20 with its exit code, or does not, so it is not looked at.
    cnf = tmp / "t.cnf"
    cnf.write_text("p cnf 2 2\n1 0\n-1 2 0\n")
    out = run(*command, cnf, check=False)
    if not {"1", "2"} <= set(out.split()):
        raise Problem("'%s' prints no model" % " ".join(command))
    return version(run(command[0], "--version", check=False)), command[0]


# What cannot run without a tool.
FLOW, GATE, BOOK = "flow", "gate", "book"

CHECKS = [
    ("Python", check_python, FLOW),
    ("pyslang", check_pyslang, FLOW),
    ("PyYAML", check_pyyaml, FLOW),
    ("Ibex", check_ibex, FLOW),
    ("Verilator", check_verilator, FLOW),
    ("C++ compiler", check_cxx, FLOW),
    ("RISC-V GCC", check_gcc, FLOW),
    ("Yosys", check_yosys, GATE),
    ("SAT solver", check_solver, GATE),
    ("openpyxl", check_openpyxl, BOOK),
]


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--ibex-root", type=Path, required=True)
    p.add_argument("--build", type=Path, required=True)
    p.add_argument("--verilator", default="verilator")
    p.add_argument("--cross", default="riscv64-unknown-elf-")
    args = p.parse_args()

    missing, other = {FLOW: [], GATE: [], BOOK: []}, []
    with tempfile.TemporaryDirectory() as tmp:
        for name, check, needed_by in CHECKS:
            try:
                have, where = check(args, Path(tmp))
            except Problem as e:
                missing[needed_by].append(name)
                print("%-13s %-3s %s" % (name, "NO", e))
                continue
            tested = TESTED.get(name)
            note = ""
            if tested and have != tested:
                other.append(name)
                note = "  (figures in doc/: %s)" % tested
            print("%-13s %-3s %-13s %s%s" % (name, "ok", have, where, note))
    print("%-13s %-3s %-13s %s" % ("build in", "", "", args.build))

    print()
    if missing[FLOW]:
        print("The flow cannot run: %s." % ", ".join(missing[FLOW]))
    elif missing[GATE]:
        print("The flow at RTL level can run. `make waive` and the gate-level flow (make gate-*)\n"
              "cannot: %s." % ", ".join(missing[GATE]))
    else:
        print("Everything the flow needs is there.")
    if missing[BOOK]:
        print("`make fmeda` writes no workbook, only the CSV file, and `make release` cannot run: "
              "openpyxl.")
    if other:
        print("Not the version the figures in doc/ were made with: %s. Yours may come out\n"
              "a little different." % ", ".join(other))
    if missing[FLOW] or missing[GATE]:
        print("Paths can be set in local.mk, see local.mk.example.")
    return 1 if missing[FLOW] else 0


if __name__ == "__main__":
    sys.exit(main())
