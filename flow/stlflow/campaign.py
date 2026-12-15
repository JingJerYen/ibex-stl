# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Run a fault campaign: one program against every fault in the list.

Three steps, each resting on the one before:

  1. golden run   the program on the simulator with nothing forceable. It has
                  to pass; its length, signature and per-cycle outputs are the
                  reference for everything else.
  2. good runs    the program on each chunk's simulator with no fault. It must
                  match the golden run exactly, or that simulator is not used:
                  marking signals forceable must not change the design.
  3. fault runs   one simulation per fault.

Results go to a database as they come in, so a campaign that is interrupted
picks up where it stopped when the same command is run again.

Every run is judged twice: by the program, which is the outcome, and by the
simulator's model of a monitor outside the core (tb/main.cpp), which is told
what the fault-free run reported and when.
"""

from __future__ import annotations

import csv
import hashlib
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path

from . import db, waive
from .build import GOLDEN, sim_binary
from .config import Config
from .partition import read_manifest

_FIELD = re.compile(r'(\w+)=("[^"]*"|\S+)')


def parse_line(out: str, event: str) -> dict[str, str] | None:
    """The key=value fields of the last `STL <event>` line, or None."""
    found = None
    for line in out.splitlines():
        if line.startswith(f"STL {event} ") or line == f"STL {event}":
            found = {k: v.strip('"') for k, v in _FIELD.findall(line)}
    return found


def campaign_dir(cfg: Config, name: str) -> Path:
    return cfg.build / "campaign" / name


@dataclass
class Golden:
    cycles: int
    signature: str | None
    obs_hash: str
    obs_file: Path
    max_cycles: int
    tests: list[int]    # the tests it reported on, in order
    monitor: list[str]  # the simulator's options for the monitor; none without tests
    monitor_min: int | None = None
    monitor_max: int | None = None


def _run(cmd: list[str], timeout: float) -> tuple[str, str | None]:
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, errors="replace")
        return p.stdout, None if p.returncode in (0, 2) else f"exit code {p.returncode}"
    except subprocess.TimeoutExpired as e:
        out = e.stdout.decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        return out, f"no result after {timeout:.0f} s"
    except OSError as e:
        # The simulator is not there or cannot be started.
        return "", f"cannot run {cmd[0]}: {e.strerror}"


def golden_run(cfg: Config, vmem: Path, out_dir: Path) -> Golden:
    obs = out_dir / "golden.obs"
    out, err = _run([str(sim_binary(cfg, GOLDEN)), f"+vmem={vmem}", "--quiet", "--obs-out",
                     str(obs)], cfg.wall_timeout)
    end = parse_line(out, "END")
    if err or not end or end.get("result") != "PASS":
        raise RuntimeError(f"the program does not pass on the golden simulator ({err}):\n{out}")
    cycles = int(end["cycle"])
    reports = [(int(c), int(t)) for c, t in
               re.findall(r"^STL SIG cycle=(\d+) test=(\d+)", out, re.M)]
    tests = [t for _, t in reports]
    golden = Golden(cycles=cycles, signature=end.get("signature"), obs_hash=end["obs_hash"],
                    obs_file=obs, max_cycles=int(cycles * cfg.hang_factor) + 1000, tests=tests,
                    monitor=[])
    if reports:
        # The monitor's window, from how far apart the reports of this run are:
        # the first counts from reset.
        at = [0] + [c for c, _ in reports]
        gaps = [b - a for a, b in zip(at, at[1:])]
        golden.monitor_min = int(min(gaps) * cfg.monitor_window[0])
        golden.monitor_max = int(max(gaps) * cfg.monitor_window[1])
        golden.monitor = ["--monitor-tests", ",".join(map(str, tests)), "--monitor-min",
                          str(golden.monitor_min), "--monitor-max", str(golden.monitor_max)]
    return golden


def good_run(cfg: Config, chunk: str, vmem: Path, golden: Golden) -> tuple[bool, str]:
    out, err = _run([str(sim_binary(cfg, chunk)), f"+vmem={vmem}", "--quiet", "--obs-ref",
                     str(golden.obs_file), "--max-cycles", str(golden.max_cycles),
                     *golden.monitor], cfg.wall_timeout)
    end = parse_line(out, "END")
    if err or not end:
        return False, err or "no result"
    same = (end.get("result") == "PASS" and int(end["cycle"]) == golden.cycles
            and end.get("signature") == golden.signature and end.get("obs") == "same"
            and end.get("monitor", "pass") == "pass")
    return same, "" if same else f"differs from the golden run: {end}"


def classify(out: str, err: str | None) -> dict:
    """Turn one fault run's output into a result row."""
    abort = parse_line(out, "ABORT")
    if abort:
        return {"outcome": db.NOT_INJECTABLE, "detail": abort.get("reason")}
    inject = parse_line(out, "INJECT")
    end = parse_line(out, "END")
    if err or not end or not inject:
        return {"outcome": db.SIM_ERROR,
                "detail": err or ("fault was never injected" if end else "no result")}
    result = end.get("result")
    differs = end.get("obs") == "differs"
    row = {
        "end_result": result,
        "end_cycle": int(end["cycle"]),
        "value": end.get("mcause") or end.get("signature"),
        "test": int(end["test"]) if "test" in end else None,
        "obs_differs": int(differs),
        "obs_first_diff": int(end["obs_first_diff"]) if "obs_first_diff" in end else None,
        "inject_cycle": int(inject["cycle"]),
        # The status word as written, when the simulator read it as something else.
        "detail": f"status={end['status']}" if "status" in end else None,
        "monitor": end.get("monitor"),
    }
    row["outcome"] = {
        "FAIL": db.DETECTED_SIGNATURE,
        "TRAP": db.DETECTED_TRAP,
        "TIMEOUT": db.DETECTED_HANG,
        "PASS": db.UNDETECTED_OBSERVED if differs else db.UNDETECTED_SILENT,
    }.get(result, db.ABNORMAL_END)
    return row


def force_signal(signal: str, bit: int, sa: int, chunk: str) -> tuple[str, int, int]:
    """What the simulator has to force for a fault: here, the faulty bit itself."""
    return signal, bit, sa


def _fault_run(cfg: Config, vmem: Path, golden: Golden, fault: tuple, force) -> tuple[int, dict]:
    fault_id, signal, bit, sa, chunk = fault
    signal, bit, value = force(signal, bit, sa, chunk)
    out, err = _run([str(sim_binary(cfg, chunk)), f"+vmem={vmem}", "--quiet", "--obs-ref",
                     str(golden.obs_file), "--max-cycles", str(golden.max_cycles),
                     "--inject-signal", signal, "--inject-bit", str(bit), "--inject-type",
                     str(value), *golden.monitor], cfg.wall_timeout)
    return fault_id, classify(out, err)


def _load_faults(con, manifest: list[dict]) -> bool:
    """Put the fault list in the database; False if it holds a different one."""
    rows = []
    for c in manifest:
        with open(c["signals"], newline="") as f:
            for s in csv.DictReader(f):
                for bit in range(int(s["width"])):
                    for sa in (0, 1):
                        rows.append((s["path"], bit, sa, s["unit"], s["module"], s["var"],
                                     c["name"]))
    con.executemany("INSERT OR IGNORE INTO fault (signal, bit, sa, unit, module, var, chunk) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?)", rows)
    con.commit()
    return con.execute("SELECT COUNT(*) FROM fault").fetchone()[0] == len(rows)


_RESULT_COLS = ["outcome", "end_result", "end_cycle", "value", "test", "obs_differs",
                "obs_first_diff", "inject_cycle", "detail", "monitor"]


def run(cfg: Config, vmem: Path, name: str, jobs: int, only_chunks: list[str] | None,
        limit: int | None, fresh: bool = False, force=force_signal) -> int:
    """`force` turns a fault into the bit the simulator forces, and the value.
    The gate-level flow passes its own: there a fault is a pin of a cell, and
    what is forced is a bit of the netlist's stuck-at vectors."""
    vmem = vmem.resolve()
    out_dir = campaign_dir(cfg, name)
    out_dir.mkdir(parents=True, exist_ok=True)
    if fresh:
        for old in out_dir.glob("results.db*"):
            old.unlink()
    manifest = read_manifest(cfg)
    jobs = jobs or os.cpu_count() or 1

    print(f"golden run of {vmem.name}", flush=True)
    golden = golden_run(cfg, vmem, out_dir)
    print(f"  {golden.cycles} cycles; a faulty run is cut off at {golden.max_cycles}",
          flush=True)
    if golden.monitor:
        print(f"  the monitor wants {len(golden.tests)} reports, each {golden.monitor_min} to "
              f"{golden.monitor_max} cycles after the one before", flush=True)

    sha = hashlib.sha256(vmem.read_bytes()).hexdigest()
    con = db.connect(out_dir / "results.db")
    prev = con.execute("SELECT sha256 FROM program WHERE name = ?", (name,)).fetchone()
    if prev and prev[0] != sha:
        print(f"error: {out_dir / 'results.db'} holds results of a different build of "
              f"'{name}'. Pass --fresh to discard them, or another --name.", file=sys.stderr)
        return 1
    con.execute("INSERT OR REPLACE INTO program VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (name, sha, golden.cycles, golden.signature, golden.obs_hash, golden.max_cycles,
                 golden.monitor_min, golden.monitor_max))
    con.execute("DELETE FROM test")
    con.executemany("INSERT OR IGNORE INTO test VALUES (?)", [(t,) for t in golden.tests])
    if not _load_faults(con, manifest):
        print(f"error: {out_dir / 'results.db'} was made with a different fault list. "
              f"Pass --fresh to discard it, or another --name.", file=sys.stderr)
        return 1
    waived = db.load_waive(con, waive.read(cfg.faults_dir / "waive.csv"))
    print(f"  {waived} faults are waived by the analysis; they are injected all the same",
          flush=True)

    chunks = [c["name"] for c in manifest if not only_chunks or c["name"] in only_chunks]
    print(f"good runs on {len(chunks)} simulators", flush=True)
    with ThreadPoolExecutor(jobs) as pool:
        checks = list(pool.map(lambda c: (c, *good_run(cfg, c, vmem, golden)), chunks))
    usable = []
    for chunk, ok, detail in checks:
        con.execute("INSERT OR REPLACE INTO chunk VALUES (?, ?, ?)", (chunk, int(ok), detail))
        if ok:
            usable.append(chunk)
        else:
            print(f"  {chunk}: NOT USED, {detail}", flush=True)
    con.commit()

    todo: list[tuple] = []
    for chunk in usable:
        rows = con.execute(
            "SELECT f.id, f.signal, f.bit, f.sa, f.chunk FROM fault f "
            "LEFT JOIN result r ON r.fault_id = f.id "
            "WHERE f.chunk = ? AND r.fault_id IS NULL ORDER BY f.id", (chunk,)).fetchall()
        todo.extend(rows[:limit] if limit else rows)
    total = con.execute("SELECT COUNT(*) FROM fault").fetchone()[0]
    print(f"fault runs: {len(todo)} to do of {total} faults, {jobs} at a time", flush=True)

    start = last = time.monotonic()
    done = 0
    sql = (f"INSERT OR REPLACE INTO result (fault_id, {', '.join(_RESULT_COLS)}) "
           f"VALUES (?, {', '.join('?' * len(_RESULT_COLS))})")
    with ThreadPoolExecutor(jobs) as pool:
        futures = [pool.submit(_fault_run, cfg, vmem, golden, f, force) for f in todo]
        try:
            for fut in as_completed(futures):
                fault_id, row = fut.result()
                con.execute(sql, (fault_id, *(row.get(c) for c in _RESULT_COLS)))
                done += 1
                now = time.monotonic()
                if now - last >= 10 or done == len(todo):
                    con.commit()
                    rate = done / (now - start)
                    left = (len(todo) - done) / rate if rate else 0
                    print(f"  {done}/{len(todo)}  {rate:.0f} runs/s  about {left:.0f} s left",
                          flush=True)
                    last = now
        except KeyboardInterrupt:
            for fut in futures:
                fut.cancel()
            con.commit()
            print("interrupted; run the same command again to continue", file=sys.stderr)
            return 130
    con.commit()
    con.close()
    if len(usable) != len(chunks):
        print(f"error: {len(chunks) - len(usable)} of {len(chunks)} simulators could not be "
              f"used, so their faults have no result. Build them again (`stlflow build`) "
              f"and run this command once more.", file=sys.stderr)
        return 1
    return 0
