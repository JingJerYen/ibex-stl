# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The gate-level flow: the same campaign, on a gate netlist of the core.

    netlist  synthesise the core to gates with Yosys, module by module
    faults   list every pin of every cell, and cut the list into chunks
    build    one simulator per chunk, and one of the netlist as it is
    run      one simulation per fault
    report   coverage by unit, and by instance of the RTL hierarchy
    fmeda    the same by part of the core, as a workbook for a failure-mode analysis

It is a flow of its own next to the RTL one: its fault list, simulators and
results live under <build>/gate and nothing of the RTL flow is needed to run
it. The testbench, the simulator's main program and the campaign itself are
the same, so the two can be compared.
"""

from __future__ import annotations

import dataclasses
from pathlib import Path

from ..config import Config


def gate_config(cfg: Config) -> Config:
    """The configuration as the gate-level flow sees it: all under <build>/gate."""
    return dataclasses.replace(cfg, build=cfg.build / "gate")


def netlist_dir(cfg: Config) -> Path:
    """Where `netlist` puts what Yosys made; `cfg` is the gate configuration."""
    return cfg.build / "netlist"


def main(cfg: Config, args) -> int:
    """The `stlflow gate <step>` commands; `cfg` is the flow's configuration."""
    rtl, cfg = cfg, gate_config(cfg)
    if args.gate_cmd == "netlist":
        from . import synth
        out = synth.synthesise(cfg)
        print(f"netlist written to {out}")
        return 0

    if args.gate_cmd == "faults":
        from . import design, sites
        netlist = design.load(netlist_dir(cfg) / "netlist.json",
                              netlist_dir(cfg) / "hierarchy.json", cfg.analysis_top)
        found = sites.list_sites(cfg, netlist)
        chunks = sites.write(cfg, netlist, found)
        text = sites.summary(cfg, netlist, found)
        (cfg.faults_dir / "summary.txt").write_text(text + "\n")
        print(text)
        print(f"{len(found)} pins, {2 * len(found)} faults; {len(chunks)} chunks of up to "
              f"{cfg.gate_chunk_sites} pins, in {cfg.faults_dir}")
        return 0

    if args.gate_cmd == "build":
        from .. import build
        from . import sites
        return 1 if build.build_all(cfg, args.jobs, sites.golden(cfg)) else 0

    if args.gate_cmd == "run":
        from .. import campaign
        from ..partition import read_manifest
        from . import check, sites
        if not check.against_rtl(rtl, cfg, args.vmem):
            return 1
        return campaign.run(cfg, args.vmem, args.name or args.vmem.stem, args.jobs, args.chunk,
                            args.limit, args.fresh, sites.forcer(cfg, read_manifest(cfg)))

    if args.gate_cmd == "report":
        from . import report
        return report.report(cfg, args.name, args.csv, args.blocks_csv)

    if args.gate_cmd == "fmeda":
        from . import fmeda
        return fmeda.run(cfg, args.name, args.out)

    return 2
