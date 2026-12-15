# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The fault list of the gate-level flow, and its chunks.

A fault site is one pin of one cell: every input and every output of every
gate, flop and latch, clock and reset pins included. Each site has two
faults, stuck-at-0 and stuck-at-1. A site is named by the path of its cell in
the RTL hierarchy and the pin, below the instance of the core in the
testbench:

    u_core.u_top.u_ibex_core.ex_block_i.alu_i.U123.A
    u_core.u_top.u_ibex_core.cs_registers_i.u_mepc_csr.rdata_q_reg[7].D

The ports of the core are not sites. A fault on a net inside the core is the
fault on the output pin that drives it; one that only one reader sees is the
fault on that reader's input pin.

Faults are not collapsed: equivalent ones are all in the list and all
simulated.

Which faults cannot have any effect is found by the analysis of the RTL flow
(waive.py), run on this netlist. It judges nets; for pins:

  - an output pin is the net it drives;
  - an input pin stuck at the value its net always has changes nothing;
  - otherwise an input pin can only be seen through its cell, so it is
    unobservable when the cell's output is, or when it is the data input a
    multiplexer with a constant select never takes.

A pin the analysis has nothing to say about takes the reason the
configuration declares for its path, if it declares one.
"""

from __future__ import annotations

import csv
import json
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

from .. import netlist as nlmod
from .. import waive
from ..config import Config
from . import netlist_dir
from .design import Design, write_verilog

GOLDEN_NETLIST = "golden.sv"


@dataclass
class Site:
    path: str        # as in the database: u_core.<cell>.<pin>
    cell: int        # index in Design.cells
    port: str
    output: bool
    unit: str
    instance: str    # below the top of the testbench: u_core.u_top...
    module: str
    type: str
    waived: tuple[str | None, str | None]   # why stuck-at-0 and stuck-at-1 have no effect


def _verdicts(an: waive.Analysis, typ: str, port: str, output: bool, b: int,
              outs: list[int], sel: int | None) -> tuple[str | None, str | None]:
    if output:
        return an.verdict(b, 0, False), an.verdict(b, 1, False)
    val = an.val[b]
    # The walk that stops where no difference can pass holds for a bit that is
    # not constant and reaches no reset (waive.py); a pin is such a bit.
    refined = val == waive.X and b not in an.reset_logic and port != "R"
    cone = an.refined if refined else an.plain
    hidden = all(o not in cone for o in outs)
    if refined and typ == "$_MUX_" and sel is not None and port in "AB":
        hidden = hidden or an.val[sel] == (1 if port == "A" else 0)
    result = []
    for sa in (0, 1):
        if b != an.nl.x and val == sa:
            result.append(waive.CONST[sa])
        else:
            result.append(waive.UNOBSERVABLE if hidden else None)
    return result[0], result[1]


def list_sites(cfg: Config, design: Design) -> list[Site]:
    nl = nlmod.load(netlist_dir(cfg) / "netlist.json", design.top)
    an = waive.Analysis(nl)

    def bit(b) -> int:
        return b if isinstance(b, int) else 0 if b == "0" else 1 if b == "1" else nl.x

    core = cfg.analysis_instance
    sites = []
    for ci, cell in enumerate(design.cells):
        outs = [bit(b) for _, output, b in cell.pins if output]
        sel = next((bit(b) for port, _, b in cell.pins if port == "S"), None)
        instance = f"{core}.{cell.instance}" if cell.instance else core
        for port, output, b in cell.pins:
            path = f"{core}.{cell.name}.{port}"
            found = _verdicts(an, cell.type, port, output, bit(b), outs, sel)
            declared = cfg.declared_reason(path)
            sites.append(Site(
                path=path, cell=ci, port=port, output=output, unit=cfg.unit_of(path),
                instance=instance, module=design.modules.get(cell.instance, "?"),
                type=cell.type, waived=(found[0] or declared, found[1] or declared)))
    return sites


def write(cfg: Config, design: Design, sites: list[Site]) -> list[dict]:
    """Cut the sites into chunks and write each one's netlist and site list."""
    out = cfg.faults_dir / "chunks"
    out.mkdir(parents=True, exist_ok=True)
    for old in out.glob("g*.*"):
        old.unlink()
    write_verilog(design, netlist_dir(cfg) / GOLDEN_NETLIST, {})

    with open(cfg.faults_dir / "sites.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["path", "unit", "instance", "module", "type", "pin", "direction",
                    "sa0", "sa1"])
        for s in sites:
            w.writerow([s.path, s.unit, s.instance, s.module, s.type, s.port,
                        "output" if s.output else "input", s.waived[0] or "", s.waived[1] or ""])
    with open(cfg.faults_dir / "waive.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["signal", "bit", "sa", "reason"])
        w.writerows((s.path, 0, sa, s.waived[sa]) for s in sites for sa in (0, 1) if s.waived[sa])

    size = cfg.gate_chunk_sites
    cells = str(netlist_dir(cfg) / "simcells.v")
    manifest = []
    for n, start in enumerate(range(0, len(sites), size)):
        part = sites[start:start + size]
        name = f"g{n:03d}"
        netlist = out / f"{name}.sv"
        write_verilog(design, netlist, {(s.cell, s.port): i for i, s in enumerate(part)})
        listing = out / f"{name}.csv"
        with open(listing, "w", newline="") as f:
            w = csv.writer(f)
            # The columns the campaign reads, and the site's bit in the vectors.
            w.writerow(["path", "width", "unit", "module", "var", "index"])
            for i, s in enumerate(part):
                w.writerow([s.path, 1, s.unit, s.module, f"{s.type}.{s.port}", i])
        manifest.append({"name": name, "netlist": str(netlist), "cells": cells,
                         "signals": str(listing), "sites": len(part), "faults": 2 * len(part)})
    with open(cfg.faults_dir / "manifest.json", "w") as f:
        json.dump({"golden": {"netlist": str(netlist_dir(cfg) / GOLDEN_NETLIST), "cells": cells},
                   "chunks": manifest}, f, indent=2)
        f.write("\n")
    return manifest


def golden(cfg: Config) -> dict[str, str]:
    """The netlist and cell models the golden simulator is built from."""
    with open(cfg.faults_dir / "manifest.json") as f:
        return json.load(f)["golden"]


def forcer(cfg: Config, manifest: list[dict]):
    """For the campaign: what to force for a fault, a bit of sa1 or of sa0_n."""
    index: dict[str, int] = {}
    for c in manifest:
        with open(c["signals"], newline="") as f:
            index.update((r["path"], int(r["index"])) for r in csv.DictReader(f))
    core = cfg.analysis_instance

    def force(signal: str, bit: int, sa: int, chunk: str) -> tuple[str, int, int]:
        return (f"{core}.sa1" if sa else f"{core}.sa0_n"), index[signal], sa

    return force


def summary(cfg: Config, design: Design, sites: list[Site]) -> str:
    """Cells and faults by unit, as text."""
    cells: Counter = Counter()
    storage: Counter = Counter()
    faults: Counter = Counter()
    waived: dict[str, Counter] = {}
    core = cfg.analysis_instance
    for c in design.cells:
        unit = cfg.unit_of(f"{core}.{c.name}")
        cells[unit] += 1
        storage[unit] += c.storage
    for s in sites:
        faults[s.unit] += 2
        for reason in s.waived:
            if reason:
                waived.setdefault(s.unit, Counter())[reason] += 1
    reasons = ["CONST0", "CONST1", waive.UNOBSERVABLE,
               *dict.fromkeys(d.reason for d in cfg.declared)]
    lines = [f"{'unit':<12}{'cells':>8}{'flops':>8}{'faults':>9}"
             + "".join(f"{r:>14}" for r in reasons) + f"{'waived %':>10}"]
    units = [u.name for u in cfg.units if u.name in cells] + \
            [u for u in cells if u not in {x.name for x in cfg.units}]
    total_w: Counter = Counter()
    for unit in units:
        w = waived.get(unit, Counter())
        total_w.update(w)
        lines.append(f"{unit:<12}{cells[unit]:>8}{storage[unit]:>8}{faults[unit]:>9}"
                     + "".join(f"{w[r]:>14}" for r in reasons)
                     + f"{100 * sum(w.values()) / max(faults[unit], 1):>10.1f}")
    n = sum(faults.values())
    lines.append(f"{'total':<12}{sum(cells.values()):>8}{sum(storage.values()):>8}{n:>9}"
                 + "".join(f"{total_w[r]:>14}" for r in reasons)
                 + f"{100 * sum(total_w.values()) / max(n, 1):>10.1f}")
    return "\n".join(lines)
