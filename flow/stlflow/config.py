# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The flow's configuration file (stl.toml) and the directories it works in."""

from __future__ import annotations

import os
import tomllib
from dataclasses import dataclass, field
from pathlib import Path


@dataclass(frozen=True)
class Unit:
    name: str
    prefixes: tuple[str, ...]


@dataclass(frozen=True)
class Rewrite:
    """One textual fix applied to a copy of a source file before synthesis."""
    file: Path
    find: str
    replace: str


@dataclass(frozen=True)
class Declared:
    """Faults stated to have no effect, for a reason the analysis cannot find."""
    reason: str
    why: str
    prefixes: tuple[str, ...]


@dataclass(frozen=True)
class Config:
    root: Path                 # directory of the configuration file
    build: Path                # where everything generated goes
    ibex_root: Path
    flist: Path
    testbench: tuple[Path, ...]
    top: str
    scope: str
    defines: tuple[str, ...]
    exclude: tuple[str, ...]
    chunk_signals: int
    units: tuple[Unit, ...]
    hang_factor: float
    monitor_window: tuple[float, float]
    wall_timeout: float
    yosys: str = "yosys"
    analysis_top: str = ""       # module the fault analysis is run on
    analysis_instance: str = ""  # where that module sits below the testbench top
    rewrites: tuple[Rewrite, ...] = ()
    declared: tuple[Declared, ...] = ()
    gate_chunk_sites: int = 512  # fault sites per simulator of the gate-level flow
    extra: dict = field(default_factory=dict)

    @property
    def faults_dir(self) -> Path:
        return self.build / "faults"

    @property
    def sim_dir(self) -> Path:
        return self.build / "sim"

    def declared_reason(self, path: str) -> str | None:
        """The reason a fault on `path` is declared to have no effect, or None."""
        for d in self.declared:
            if any(path.startswith(p) for p in d.prefixes):
                return d.reason
        return None

    def unit_of(self, path: str) -> str:
        for unit in self.units:
            if any(path.startswith(p) for p in unit.prefixes):
                return unit.name
        return "other"


def load(path: Path, build: Path | None = None, ibex_root: Path | None = None) -> Config:
    path = path.resolve()
    root = path.parent
    with open(path, "rb") as f:
        raw = tomllib.load(f)
    design = raw["design"]
    faults = raw.get("faults", {})
    campaign = raw.get("campaign", {})
    analysis = raw.get("analysis", {})
    gate = raw.get("gate", {})
    build = build or Path(os.environ.get("BUILD", root.parent / "ibex-build"))
    ibex_root = ibex_root or Path(os.environ.get("IBEX_ROOT", root.parent / "ibex"))
    return Config(
        root=root,
        build=Path(build).resolve(),
        ibex_root=Path(ibex_root).resolve(),
        flist=root / design["flist"],
        testbench=tuple(root / t for t in design["testbench"]),
        top=design["top"],
        scope=design["scope"],
        defines=tuple(design.get("defines", [])),
        exclude=tuple(faults.get("exclude", [])),
        chunk_signals=int(faults.get("chunk_signals", 50)),
        units=tuple(Unit(u["name"], tuple(u["prefix"])) for u in faults.get("unit", [])),
        hang_factor=float(campaign.get("hang_factor", 2.0)),
        monitor_window=tuple(float(x) for x in campaign.get("monitor_window", [0.5, 1.5])),
        wall_timeout=float(campaign.get("wall_timeout", 120)),
        yosys=os.environ.get("YOSYS") or analysis.get("yosys", "yosys"),
        analysis_top=analysis.get("top", ""),
        analysis_instance=analysis.get("instance", ""),
        rewrites=tuple(Rewrite(Path(os.path.expandvars(r["file"].replace("${IBEX_ROOT}",
                                                                         str(ibex_root)))),
                               r["find"], r["replace"]) for r in analysis.get("rewrite", [])),
        declared=tuple(Declared(d["reason"], d["why"], tuple(d["prefix"]))
                       for d in analysis.get("declared", [])),
        gate_chunk_sites=int(gate.get("chunk_sites", 512)),
    )
