# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Command line of the fault-injection flow: python3 -m stlflow <command>."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from . import config


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="stlflow", description=__doc__)
    ap.add_argument("-c", "--config", type=Path, default=Path("stl.toml"))
    ap.add_argument("--build-dir", type=Path, help="default: $BUILD or ../ibex-build")
    ap.add_argument("--ibex-root", type=Path, help="default: $IBEX_ROOT or ../ibex")
    ap.add_argument("--core-config", default="small", metavar="NAME",
                    help="configuration of the core in Ibex's ibex_configs.yaml (default: small)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("faults", help="list the fault sites and cut them into chunks")

    sub.add_parser("waive", help="find the faults that cannot have any effect")

    p = sub.add_parser("build", help="build the golden simulator and one per chunk")
    p.add_argument("-j", "--jobs", type=int, default=0, help="simulators built at once")

    p = sub.add_parser("run", help="run the fault campaign for one program")
    p.add_argument("vmem", type=Path, help="the program, as a $readmemh file")
    p.add_argument("--name", help="name of the program in the database (default: file name)")
    p.add_argument("-j", "--jobs", type=int, default=0, help="simulations run at once")
    p.add_argument("--chunk", action="append", help="only these chunks (repeatable)")
    p.add_argument("--limit", type=int, help="at most this many faults per chunk")
    p.add_argument("--fresh", action="store_true", help="discard earlier results of this name")

    p = sub.add_parser("report", help="print the coverage of one program")
    p.add_argument("--name", required=True)
    p.add_argument("--csv", type=Path, help="also write one row per fault here")

    # The gate-level flow: the same steps, on a netlist of the core.
    p = sub.add_parser("gate", help="the gate-level flow; `gate -h` lists its steps")
    gsub = p.add_subparsers(dest="gate_cmd", required=True)
    gsub.add_parser("netlist", help="synthesise the core to a gate netlist (needs Yosys)")
    gsub.add_parser("faults", help="list every pin of every cell and cut the list into chunks")
    g = gsub.add_parser("build", help="build the golden simulator and one per chunk")
    g.add_argument("-j", "--jobs", type=int, default=0, help="simulators built at once")
    g = gsub.add_parser("run", help="run the fault campaign for one program")
    g.add_argument("vmem", type=Path, help="the program, as a $readmemh file")
    g.add_argument("--name", help="name of the program in the database (default: file name)")
    g.add_argument("-j", "--jobs", type=int, default=0, help="simulations run at once")
    g.add_argument("--chunk", action="append", help="only these chunks (repeatable)")
    g.add_argument("--limit", type=int, help="at most this many faults per chunk")
    g.add_argument("--fresh", action="store_true", help="discard earlier results of this name")
    g = gsub.add_parser("report", help="print the coverage of one program")
    g.add_argument("--name", required=True)
    g.add_argument("--csv", type=Path, help="also write one row per fault here")
    g.add_argument("--blocks-csv", type=Path, help="also write one row per instance here")

    g = gsub.add_parser("fmeda", help="write the FMEDA workbook of one program")
    g.add_argument("--name", required=True)
    g.add_argument("--out", type=Path, help="write it to this directory, not <build>/gate/fmeda")

    args = ap.parse_args(argv)
    cfg = config.load(args.config, args.build_dir, args.ibex_root, args.core_config)

    if args.cmd == "gate":
        from . import gate
        return gate.main(cfg, args)

    if args.cmd == "faults":
        from . import enumerate as enum
        from . import partition
        signals = enum.enumerate_signals(cfg)
        enum.write_signals(signals, cfg.faults_dir / "signals.csv")
        print(enum.summary(signals))
        chunks = partition.partition(signals, cfg.chunk_signals)
        partition.write(chunks, cfg)
        print(f"{len(chunks)} chunks of up to {cfg.chunk_signals} signals, in {cfg.faults_dir}")
        stale = cfg.faults_dir / "waive.csv"
        if stale.exists():
            stale.unlink()
            print("the waive list belonged to the old fault list and was removed; "
                  "run `waive` again")
        return 0

    if args.cmd == "waive":
        from . import waive
        return waive.run(cfg)

    if args.cmd == "build":
        from . import build
        failed = build.build_all(cfg, args.jobs)
        return 1 if failed else 0

    if args.cmd == "run":
        from . import campaign
        return campaign.run(cfg, args.vmem, args.name or args.vmem.stem, args.jobs,
                            args.chunk, args.limit, args.fresh)

    if args.cmd == "report":
        from . import report
        return report.report(cfg, args.name, args.csv)

    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RuntimeError as e:
        sys.exit(f"error: {e}")
