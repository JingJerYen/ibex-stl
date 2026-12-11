# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Coverage of one campaign, by unit.

Detection is reported by mechanism, because the mechanisms are not worth the
same: a signature mismatch is the library's own doing, a trap needs a handler
that reports it, and a hang needs a watchdog outside the core. So does a run
that ends without a readable result: it counts as detected because the system
is assumed to take anything but a correct pass, in time, for a failure.

Coverage is given twice: over every fault, and over the faults left after
taking out the ones the analysis found to have no effect (waive.py). Waived
faults are injected like any other. One that does anything but pass silently
contradicts the analysis and is listed.
"""

from __future__ import annotations

import csv
import sys
from collections import Counter
from pathlib import Path

from . import db, waive
from .campaign import campaign_dir
from .config import Config

_COLS = [("sig", db.DETECTED_SIGNATURE), ("trap", db.DETECTED_TRAP), ("hang", db.DETECTED_HANG),
         ("abnormal", db.ABNORMAL_END), ("observed", db.UNDETECTED_OBSERVED),
         ("silent", db.UNDETECTED_SILENT)]
_RUN = [o for _, o in _COLS]


def _pct(n: int, d: int) -> str:
    return f"{100 * n / d:.2f}" if d else "-"


def _detected(c: Counter) -> tuple[int, int, int, int]:
    sig = c[db.DETECTED_SIGNATURE]
    trap = sig + c[db.DETECTED_TRAP]
    hang = trap + c[db.DETECTED_HANG]
    return sig, trap, hang, hang + c[db.ABNORMAL_END]


def report(cfg: Config, name: str, csv_out: Path | None) -> int:
    path = campaign_dir(cfg, name) / "results.db"
    if not path.exists():
        print(f"error: no campaign database at {path}", file=sys.stderr)
        return 1
    con = db.connect(path)
    prog = con.execute("SELECT golden_cycles FROM program").fetchone()
    # The analysis may have been run, or run again, after the campaign.
    db.load_waive(con, waive.read(cfg.faults_dir / "waive.csv"))

    every: dict[str, Counter] = {}    # unit -> outcome -> faults
    kept: dict[str, Counter] = {}     # the same, without the waived faults
    waived: dict[str, Counter] = {}   # unit -> reason -> faults
    for unit, outcome, reason, n in con.execute(
            "SELECT f.unit, COALESCE(r.outcome, 'not_run'), w.reason, COUNT(*) FROM fault f "
            "LEFT JOIN result r ON r.fault_id = f.id LEFT JOIN waive w ON w.fault_id = f.id "
            "GROUP BY 1, 2, 3"):
        every.setdefault(unit, Counter())[outcome] += n
        if reason:
            waived.setdefault(unit, Counter())[reason] += n
        else:
            kept.setdefault(unit, Counter())[outcome] += n

    units = [u.name for u in cfg.units if u.name in every]
    units += [u for u in every if u not in units]
    rows = [(u, every[u], kept.get(u, Counter()), waived.get(u, Counter())) for u in units]
    rows.append(("total", sum(every.values(), Counter()), sum(kept.values(), Counter()),
                 sum(waived.values(), Counter())))

    print(f"program {name}: {prog[0]} cycles fault-free")
    print()
    print("Faults, and what happened to the ones that are not waived")
    head = (f"{'unit':<12}{'faults':>8}{'waived':>8}{'kept':>8}"
            + "".join(f"{c:>9}" for c, _ in _COLS))
    print(head)
    print("-" * len(head))
    for i, (unit, e, k, w) in enumerate(rows):
        if i == len(rows) - 1:
            print("-" * len(head))
        print(f"{unit:<12}{sum(e.values()):>8}{sum(w.values()):>8}{sum(k.values()):>8}"
              + "".join(f"{k[o]:>9}" for o in _RUN))
    print()
    print("Coverage in %, detection mechanisms added up from left to right")
    head = (f"{'':<12}{'-------- all faults --------':>34}{'------ without waived ------':>36}")
    print(head)
    cols = f"{'sig':>10}{'+trap':>8}{'+hang':>8}{'+abn':>8}"
    print(f"{'unit':<12}{cols}{'':2}{cols}")
    print("-" * 82)
    for i, (unit, e, k, w) in enumerate(rows):
        if i == len(rows) - 1:
            print("-" * 82)
        # Over the faults that were simulated and gave a result.
        e_run, k_run = sum(e[o] for o in _RUN), sum(k[o] for o in _RUN)
        a, b = _detected(e), _detected(k)
        print(f"{unit:<12}{_pct(a[0], e_run):>10}" + "".join(f"{_pct(n, e_run):>8}" for n in a[1:])
              + f"{_pct(b[0], k_run):>12}" + "".join(f"{_pct(n, k_run):>8}" for n in b[1:]))
    print()
    print("sig: the program's own signature check failed    trap: unexpected trap")
    print("hang: no result within the cycle limit")
    print("abnormal (abn): ended without a readable result. Detected, on the assumption")
    print("  that the system takes anything but a correct pass, in time, for a failure.")
    print("observed: passed, but the core's outputs differed from the fault-free run")
    print("silent: passed, and the core's outputs never differed")

    # Which test was running when a fault showed. A fault is counted under
    # the first test that catches it, since the program stops there. A fault
    # can also garble the number the program reports, or strike outside any
    # test: those are under "other".
    known = [t for (t,) in con.execute("SELECT id FROM test ORDER BY id")]
    by_test: dict[object, Counter] = {t: Counter() for t in known}
    for test, outcome, n in con.execute(
            "SELECT r.test, r.outcome, COUNT(*) FROM result r "
            "WHERE r.outcome IN (?, ?, ?, ?) GROUP BY 1, 2",
            (db.DETECTED_SIGNATURE, db.DETECTED_TRAP, db.DETECTED_HANG, db.ABNORMAL_END)):
        by_test.setdefault(test if test in known else "other", Counter())[outcome] += n
    if known:
        print()
        print("Detected faults by the test that was running")
        print(f"{'test':<12}{'sig':>8}{'trap':>9}{'hang':>9}{'abnormal':>9}")
        for test, c in by_test.items():
            print(f"{test:<12}{c[db.DETECTED_SIGNATURE]:>8}{c[db.DETECTED_TRAP]:>9}"
                  f"{c[db.DETECTED_HANG]:>9}{c[db.ABNORMAL_END]:>9}")
        print()

    fixed = con.execute(
        "SELECT end_result, COUNT(*) FROM result WHERE detail LIKE 'status=%' "
        "AND end_result IN ('PASS', 'FAIL', 'TRAP') GROUP BY 1 ORDER BY 1").fetchall()
    if fixed:
        print(f"{sum(n for _, n in fixed)} results were read from a status word with one wrong "
              f"bit: " + ", ".join(f"{n} {r}" for r, n in fixed))

    total_w = rows[-1][3]
    if total_w:
        print("waived: " + ", ".join(f"{n} {r}" for r, n in sorted(total_w.items())))
        wrong = con.execute(
            "SELECT f.signal, f.bit, f.sa, w.reason, r.outcome FROM waive w "
            "JOIN fault f ON f.id = w.fault_id JOIN result r ON r.fault_id = f.id "
            "WHERE r.outcome NOT IN (?, ?) ORDER BY f.id",
            (db.UNDETECTED_SILENT, db.NOT_INJECTABLE)).fetchall()
        checked = con.execute("SELECT COUNT(*) FROM waive w JOIN result r "
                              "ON r.fault_id = w.fault_id").fetchone()[0]
        if wrong:
            print(f"ERROR: {len(wrong)} waived faults had an effect in simulation. "
                  f"The analysis is wrong about them:")
            for signal, bit, sa, reason, outcome in wrong[:20]:
                print(f"  {signal}[{bit}] stuck-at-{sa}: waived as {reason}, was {outcome}")
            if len(wrong) > 20:
                print(f"  ... and {len(wrong) - 20} more")
        else:
            print(f"all {checked} waived faults that were simulated passed silently, "
                  f"as the analysis says")
    else:
        print("no faults are waived: run `stlflow waive` for the analysis")

    total = rows[-1][1]
    for key, text in ((db.NOT_INJECTABLE, "could not be injected"),
                      (db.SIM_ERROR, "ended in a simulation error"), ("not_run", "not run")):
        if total[key]:
            print(f"{total[key]} faults {text}; they are not in the percentages")
    for chunk, detail in con.execute("SELECT name, detail FROM chunk WHERE ok = 0"):
        print(f"simulator {chunk} was not used: {detail}")

    if csv_out:
        with open(csv_out, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["signal", "bit", "sa", "unit", "module", "chunk", "waived", "outcome",
                        "end_result", "end_cycle", "value", "test", "obs_differs",
                        "obs_first_diff", "detail"])
            w.writerows(con.execute(
                "SELECT f.signal, f.bit, f.sa, f.unit, f.module, f.chunk, w.reason, r.outcome, "
                "r.end_result, r.end_cycle, r.value, r.test, r.obs_differs, r.obs_first_diff, "
                "r.detail "
                "FROM fault f LEFT JOIN result r ON r.fault_id = f.id "
                "LEFT JOIN waive w ON w.fault_id = f.id ORDER BY f.id"))
    return 1 if total_w and wrong else 0
