# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Build the simulators: one without forceable signals, and one per chunk."""

from __future__ import annotations

import os
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from .config import Config
from .partition import read_manifest

GOLDEN = "golden"


def sim_binary(cfg: Config, name: str) -> Path:
    return cfg.sim_dir / name / "Vstl_tb"


def _build_one(cfg: Config, name: str, vlt: str | None, threads: int) -> tuple[str, bool]:
    cmd = ["make", "-C", str(cfg.root), "sim", f"SIM={name}", f"BUILD={cfg.build}",
           f"IBEX_ROOT={cfg.ibex_root}", f"VJOBS={threads}"]
    if vlt:
        cmd.append(f"VLT={vlt}")
    log = cfg.sim_dir / f"{name}.build.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    with open(log, "w") as f:
        rc = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT).returncode
    return name, rc == 0 and sim_binary(cfg, name).exists()


def build_all(cfg: Config, jobs: int) -> list[str]:
    """Build every simulator; returns the names of those that failed."""
    todo: list[tuple[str, str | None]] = [(GOLDEN, None)]
    todo += [(c["name"], c["vlt"]) for c in read_manifest(cfg)]
    cpus = os.cpu_count() or 1
    jobs = max(1, min(jobs or cpus // 4, len(todo)))
    threads = max(1, cpus // jobs)
    failed = []
    with ThreadPoolExecutor(jobs) as pool:
        for name, ok in pool.map(lambda t: _build_one(cfg, t[0], t[1], threads), todo):
            print(f"  {name}: {'ok' if ok else 'FAILED, see ' + str(cfg.sim_dir / (name + '.build.log'))}",
                  flush=True)
            if not ok:
                failed.append(name)
    return failed
