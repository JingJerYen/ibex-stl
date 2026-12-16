# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Coverage of one gate-level campaign.

First the report of the RTL flow, which reads the same database: coverage by
unit and by detection mechanism, the monitor's judgement, the tests.

Then the table only a netlist can give: one row per instance of the RTL
hierarchy, with how many cells it is made of and how many of its faults are
detected. That is the form a failure-mode analysis wants: the share of the
cells stands in for an instance's share of the failure rate, as long as there
is no cell library to take areas from, and the coverage is the diagnostic
coverage of the self-test for that instance.

A fault is on a pin, and belongs to the instance its cell is in. Cells of
the generate blocks of a module count for that module's instance.
"""

from __future__ import annotations

import csv
from collections import Counter
from pathlib import Path

from .. import db
from .. import report as rtl_report
from ..campaign import campaign_dir
from ..config import Config

_COLS = ["instance", "module", "cells", "flops", "cells_pct", "faults", "waived", "detected",
         "coverage_pct", "coverage_without_waived_pct", "monitor_detected",
         "monitor_coverage_pct"]


def blocks(cfg: Config, con) -> list[dict]:
    """One row per instance: its cells, its faults, and what happened to them."""
    cells: Counter = Counter()
    flops: Counter = Counter()
    module: dict[str, str] = {}
    seen: set[str] = set()
    with open(cfg.faults_dir / "sites.csv", newline="") as f:
        for r in csv.DictReader(f):
            module[r["instance"]] = r["module"]
            cell = r["path"].rpartition(".")[0]
            if cell not in seen:
                seen.add(cell)
                cells[r["instance"]] += 1
                flops[r["instance"]] += r["type"].startswith(("$_DFF", "$_SDFF", "$_ALDFF",
                                                             "$_DLATCH"))
    count: dict[str, Counter] = {}
    for path, outcome, verdict, reason in con.execute(
            "SELECT f.signal, r.outcome, r.monitor, w.reason FROM fault f "
            "LEFT JOIN result r ON r.fault_id = f.id LEFT JOIN waive w ON w.fault_id = f.id"):
        # u_core.<instance>.<cell>.<pin>; a cell's name may itself hold dots,
        # so the instance is the longest one that the path starts with.
        inst = path
        while inst and inst not in cells:
            inst = inst.rpartition(".")[0]
        c = count.setdefault(inst, Counter())
        c["faults"] += 1
        c["waived"] += reason is not None
        hit = outcome in db.DETECTED
        c["detected"] += hit
        c["detected_kept"] += hit and reason is None
        c["monitor"] += verdict is not None and verdict != "pass"
        c[outcome] += 1
    total_cells = sum(cells.values())
    rows = []
    for inst in sorted(cells):
        c = count.get(inst, Counter())
        kept = c["faults"] - c["waived"]
        rows.append({
            "instance": inst, "module": module[inst], "cells": cells[inst], "flops": flops[inst],
            "cells_pct": 100 * cells[inst] / total_cells, "faults": c["faults"],
            "waived": c["waived"], "detected": c["detected"],
            "coverage_pct": 100 * c["detected"] / c["faults"] if c["faults"] else 0.0,
            "coverage_without_waived_pct": 100 * c["detected_kept"] / kept if kept else 0.0,
            "monitor_detected": c["monitor"],
            "monitor_coverage_pct": 100 * c["monitor"] / c["faults"] if c["faults"] else 0.0,
            "outcomes": {o: c[o] for o in db.OUTCOMES},
        })
    return rows


def report(cfg: Config, name: str, csv_out: Path | None, blocks_out: Path | None) -> int:
    rc = rtl_report.report(cfg, name, csv_out)
    path = campaign_dir(cfg, name) / "results.db"
    if not path.exists():
        return rc
    con = db.connect(path)
    rows = blocks(cfg, con)
    width = max(len(r["instance"]) for r in rows)
    print()
    print("By instance of the RTL hierarchy")
    print("cells %: the instance's share of all cells. cov: detected by the program, of all")
    print("its faults; kept: the same without the waived faults; monitor: detected by the")
    print("monitor outside the core, of all its faults.")
    head = (f"{'instance':<{width}}  {'cells':>6}{'flops':>6}{'cells %':>9}{'faults':>8}"
            f"{'waived':>8}{'cov %':>8}{'kept %':>8}{'monitor %':>11}")
    print(head)
    print("-" * len(head))
    for r in rows:
        print(f"{r['instance']:<{width}}  {r['cells']:>6}{r['flops']:>6}{r['cells_pct']:>9.2f}"
              f"{r['faults']:>8}{r['waived']:>8}{r['coverage_pct']:>8.2f}"
              f"{r['coverage_without_waived_pct']:>8.2f}{r['monitor_coverage_pct']:>11.2f}")
    if blocks_out:
        with open(blocks_out, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=_COLS, extrasaction="ignore")
            w.writeheader()
            for r in rows:
                w.writerow({k: f"{v:.2f}" if isinstance(v, float) else v for k, v in r.items()})
    return rc
