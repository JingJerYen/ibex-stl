# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The flow's configuration file (stl.toml) and the directories it works in."""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
import sys
import tomllib
from dataclasses import dataclass, field
from functools import cached_property
from pathlib import Path


@dataclass(frozen=True)
class Unit:
    name: str
    prefixes: tuple[str, ...]


@dataclass(frozen=True)
class Part:
    """One row of the FMEDA workbook: the module instances a part is made of."""
    name: str
    function: str
    prefixes: tuple[str, ...]


@dataclass(frozen=True)
class Rewrite:
    """One textual fix applied to a copy of a source file before synthesis."""
    file: Path
    find: str
    replace: str


@dataclass(frozen=True)
class Config:
    root: Path                 # directory of the configuration file
    core_config: str           # the core's configuration, by its name in Ibex
    build: Path                # where everything generated for it goes
    ibex_root: Path
    flist: Path
    testbench: tuple[Path, ...]
    top: str
    scope: str
    extra_defines: tuple[str, ...]
    exclude: tuple[str, ...]
    chunk_signals: int
    units: tuple[Unit, ...]
    hang_factor: float
    monitor_window: tuple[float, float]
    wall_timeout: float
    yosys: str = "yosys"
    solver: str = "yices-sat -m"    # the solver of the fault analysis
    analysis_top: str = ""       # module the fault analysis is run on
    analysis_instance: str = ""  # where that module sits below the testbench top
    rewrites: tuple[Rewrite, ...] = ()
    gate_chunk_sites: int = 512  # fault sites per simulator of the gate-level flow
    gate_parts: tuple[Part, ...] = ()
    extra: dict = field(default_factory=dict)

    @cached_property
    def defines(self) -> tuple[str, ...]:
        """The macros the RTL is read with, the core's configuration among them."""
        return self.extra_defines + _core_defines(self.ibex_root, self.core_config)

    @property
    def faults_dir(self) -> Path:
        return self.build / "faults"

    @property
    def sim_dir(self) -> Path:
        return self.build / "sim"

    def unit_of(self, path: str) -> str:
        for unit in self.units:
            if any(path.startswith(p) for p in unit.prefixes):
                return unit.name
        return "other"


def _core_defines(ibex_root: Path, name: str) -> tuple[str, ...]:
    """Every field of the configuration, as a macro for tb/stl_core.sv."""
    configs = ibex_root / "ibex_configs.yaml"
    run = subprocess.run([sys.executable, str(ibex_root / "util/ibex_config.py"),
                          "--config_filename", str(configs), name, "fusesoc_opts"],
                         capture_output=True, text=True)
    if run.returncode or not run.stdout.strip():
        raise RuntimeError(f"cannot read the configuration '{name}' from {configs}:\n{run.stderr}")
    return tuple("IBEX_CFG_" + field.removeprefix("--") for field in shlex.split(run.stdout))


def load(path: Path, build: Path | None = None, ibex_root: Path | None = None,
         core_config: str = "small") -> Config:
    path = path.resolve()
    root = path.parent
    with open(path, "rb") as f:
        raw = tomllib.load(f)
    design = raw["design"]
    faults = raw.get("faults", {})
    campaign = raw.get("campaign", {})
    analysis = raw.get("analysis", {})
    gate = raw.get("gate", {})
    # `small` has the build directory itself, any other a directory in it. The
    # Makefile has the same rule.
    build = build or Path(os.environ.get("BUILD", root.parent / "ibex-build"))
    ibex_root = ibex_root or Path(os.environ.get("IBEX_ROOT", root.parent / "ibex"))
    return Config(
        root=root,
        core_config=core_config,
        build=Path(build).resolve() / ("" if core_config == "small" else core_config),
        ibex_root=Path(ibex_root).resolve(),
        flist=root / design["flist"],
        testbench=tuple(root / t for t in design["testbench"]),
        top=design["top"],
        scope=design["scope"],
        extra_defines=tuple(design.get("defines", [])),
        exclude=tuple(faults.get("exclude", [])),
        chunk_signals=int(faults.get("chunk_signals", 50)),
        units=tuple(Unit(u["name"], tuple(u["prefix"])) for u in faults.get("unit", [])),
        hang_factor=float(campaign.get("hang_factor", 2.0)),
        monitor_window=tuple(float(x) for x in campaign.get("monitor_window", [0.5, 1.5])),
        wall_timeout=float(campaign.get("wall_timeout", 120)),
        yosys=os.environ.get("YOSYS") or analysis.get("yosys", "yosys"),
        solver=os.environ.get("STL_SOLVER") or analysis.get("solver", "yices-sat -m"),
        analysis_top=analysis.get("top", ""),
        analysis_instance=analysis.get("instance", ""),
        rewrites=tuple(Rewrite(Path(os.path.expandvars(r["file"].replace("${IBEX_ROOT}",
                                                                         str(ibex_root)))),
                               r["find"], r["replace"]) for r in analysis.get("rewrite", [])),
        gate_chunk_sites=int(gate.get("chunk_sites", 512)),
        gate_parts=tuple(Part(p["name"], p["function"], tuple(p["prefix"]))
                         for p in gate.get("part", [])),
    )


def find_solver(command: str, yosys: str) -> list[str]:
    """The solver's command line; the program is on the PATH or next to Yosys."""
    words = shlex.split(command)
    found = shutil.which(words[0])
    if not found and (exe := shutil.which(yosys)):
        found = shutil.which(words[0], path=str(Path(exe).resolve().parent))
    if not found:
        raise RuntimeError(f"cannot find the solver '{words[0]}'. The analysis needs a SAT "
                           f"solver that takes a DIMACS file and prints a model (yices-sat of "
                           f"the OSS CAD Suite); set $STL_SOLVER or `solver` in [analysis].")
    return [found, *words[1:]]
