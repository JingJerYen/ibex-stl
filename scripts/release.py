#!/usr/bin/env python3
# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Pack a release: the library, its coverage reports, and what they belong to.

A coverage figure is worth something only for the program it was measured
with. So nothing is packed unless both campaigns, at RTL and at gate level,
were run with the very program that this commit builds, and unless the
repository and the Ibex sources are as committed.

The same commit and the same campaigns give the same package, byte for byte.
"""

import argparse
import gzip
import hashlib
import importlib.util
import io
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent


def out(*cmd, cwd=REPO) -> str:
    return subprocess.run([str(c) for c in cmd], cwd=cwd, check=True, capture_output=True,
                          text=True).stdout.strip()


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def gz(path: Path) -> None:
    Path(f"{path}.gz").write_bytes(gzip.compress(path.read_bytes(), mtime=0))
    path.unlink()


def contents(path: Path) -> list[bytes]:
    """What is in a file, unpacked if it is a packed one."""
    if path.suffix == ".gz":
        return [gzip.decompress(path.read_bytes())]
    if path.suffix == ".xlsx":
        with zipfile.ZipFile(path) as z:
            return [z.read(name) for name in z.namelist()]
    return [path.read_bytes()]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("version", help="for example v0.1.0")
    ap.add_argument("--build", type=Path, required=True, help="where the library was built")
    ap.add_argument("--campaigns", type=Path, required=True, help="build directory of the campaigns")
    ap.add_argument("--core-config", default="small", help="configuration of the core")
    ap.add_argument("--ibex-root", type=Path, required=True)
    ap.add_argument("--cross", required=True)
    ap.add_argument("--faultgrade", type=Path, required=True, help="checkout of faultgrade")
    args = ap.parse_args()

    # `small` has the build directory itself, any other a directory in it.
    within = "" if args.core_config == "small" else args.core_config
    build, campaigns = args.build / within, args.campaigns / within

    if not re.fullmatch(r"v\d+\.\d+\.\d+(-[\w.]+)?", args.version):
        sys.exit(f"error: {args.version!r} is not a version like v0.1.0")
    if not importlib.util.find_spec("openpyxl"):
        sys.exit("error: the FMEDA workbook needs the Python package openpyxl "
                 "(pip install openpyxl)")
    tool = args.faultgrade.resolve()
    for what, root in (("the repository", REPO), ("Ibex", args.ibex_root), ("faultgrade", tool)):
        if out("git", "status", "--porcelain", cwd=root):
            sys.exit(f"error: {what} has changes that are not committed")
    program = sha256(build / "sw/stl/stl.vmem")
    for level in ("", "gate"):
        path = campaigns / level / "campaign/stl/results.db"
        if not path.exists():
            sys.exit(f"error: no campaign in {path}")
        con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
        if con.execute("SELECT sha256 FROM program").fetchone()[0] != program:
            sys.exit(f"error: the campaign in {path} was run with another program than "
                     f"this commit builds")

    name = "-".join(["ibex-stl", args.version] + ([within] if within else []))
    top = build / "release" / name
    shutil.rmtree(top, ignore_errors=True)
    reports = top / "reports"
    reports.mkdir(parents=True)

    shutil.copytree(build / "lib", top / "lib")
    for f in out("git", "ls-files", "stl", "doc", "LICENSE").splitlines():
        (top / f).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(REPO / f, top / f)

    when = int(out("git", "show", "-s", "--format=%ct", "HEAD"))

    def flow(what: str, *cmd) -> str:
        cmd = [sys.executable, "-m", "faultgrade", "--build-dir", campaigns, *cmd]
        run = subprocess.run([str(c) for c in cmd], cwd=REPO, capture_output=True, text=True,
                             env={"PYTHONPATH": str(tool), "PATH": "/usr/bin:/bin",
                                  "IBEX_ROOT": str(args.ibex_root), "CONFIG": args.core_config,
                                  "SOURCE_DATE_EPOCH": str(when)})
        if run.returncode:
            sys.exit(f"error: the {what} failed:\n{run.stdout}{run.stderr}")
        return run.stdout

    for level, gate, more in (("rtl", [], []),
                              ("gate", ["gate"],
                               ["--blocks-csv", reports / "gate-instances.csv"])):
        faults = reports / f"{level}-faults.csv"
        printed = flow(f"{level} report", *gate, "report", "--name", "stl", "--csv", faults, *more)
        # The last lines say where the CSV files went, on this machine.
        text = "".join(line for line in printed.splitlines(True)
                       if str(args.campaigns) not in line and str(args.build) not in line)
        (reports / f"{level}-coverage.txt").write_text(text)
        gz(faults)
    flow("FMEDA workbook", "gate", "fmeda", "--name", "stl", "--out", reports)

    log = (campaigns / "gate/netlist/yosys.log").read_text(errors="replace")
    yosys = re.search(r"Yosys (\d\S*)", log)
    (top / "VERSIONS.txt").write_text(f"""\
ibex-stl       {args.version}, commit {out("git", "rev-parse", "HEAD")}
faultgrade     commit {out("git", "rev-parse", "HEAD", cwd=tool)}
Ibex           commit {out("git", "rev-parse", "HEAD", cwd=args.ibex_root)}, configuration {args.core_config}
compiler       {out(args.cross + "gcc", "--version").splitlines()[0]}
Verilator      {out("verilator", "--version").removeprefix("Verilator ")}
Yosys          {yosys.group(1) if yosys else "unknown"} (gate netlist)
test program   sha256 {program}

lib/libstl.a is built for this configuration of the core and for the testbench
of the repository (lib/include/stl_config.h). Another system needs the library
built from stl/ with a stl_config.h and a stl_expected.h of its own.

The reports in reports/ are for this program on this version of the core, with
permanent stuck-at faults. The gate netlist is one synthesis among many.
reports/stl-fmeda.xlsx is a template to support a failure-mode analysis. It has
the measured numbers; the failure rates and judgements are yours to fill in,
see doc/fmeda.md of faultgrade,
https://github.com/JingJerYen/faultgrade.
doc/assumptions.md has what the library and the figures take for granted.
Neither the library nor the reports have been assessed or certified by anybody.
""")
    files = sorted(p for p in top.rglob("*") if p.is_file())
    (top / "SHA256SUMS").write_text(
        "".join(f"{sha256(p)}  {p.relative_to(top)}\n" for p in files))

    # Nothing of this machine goes into the package.
    home = str(Path.home())
    for p in files:
        if any(home.encode() in data for data in contents(p)):
            sys.exit(f"error: {p.relative_to(top)} contains {home}")

    def plain(info: tarfile.TarInfo) -> tarfile.TarInfo:
        info.uid = info.gid = 0
        info.uname = info.gname = ""
        info.mtime = when
        info.mode = 0o755 if info.isdir() else 0o644
        return info

    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        tar.add(top, name, filter=plain)
    package = top.parent / f"{name}.tar.gz"
    package.write_bytes(gzip.compress(buf.getvalue(), mtime=0))
    (top.parent / f"{package.name}.sha256").write_text(f"{sha256(package)}  {package.name}\n")
    print(f"{package}: {package.stat().st_size / 1e6:.1f} MB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
