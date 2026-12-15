# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Find the faults that cannot have any effect, without simulating them.

The analysis runs on a gate netlist of the design (netlist.py) and gives a
fault one of these reasons, or none:

  CONST0, CONST1   The bit always has this value, so holding it there changes
                   nothing. (Holding it at the other value is another fault.)
  UNOBSERVABLE     Nothing the bit can change ever reaches an output.

The configuration can declare more: faults below a path that have no effect
for a reason given there, which this analysis cannot find. They are listed
under the reason's own name, and only where the analysis has none of its own.

Which bits are constant
    Values are 0, 1 or unknown. The inputs of the analysed module, undriven
    bits and whatever is not modelled are unknown; everything is computed
    from those, so a bit that comes out as 0 or 1 has that value whatever the
    unknown bits do. For flops it is an induction: assume every flop with a
    constant reset value never leaves it, compute, and drop the assumption
    for each flop whose next value comes out as anything else; repeat until
    none is dropped. The flops that are left stay at their reset value for
    as long as the design is reset once at the start.

Which bits are observable
    Walk back from the outputs. The plain walk follows every input of every
    gate and flop. The refined walk stops where no difference can pass: at a
    constant bit, at the input a multiplexer with a constant select does not
    take, at the data input of a flop whose enable is constantly off.

    The refined walk is right for a bit that is not constant: stuck at 0 or
    1, it still only takes values that "unknown" already covered, so every
    constant found above is still a constant with the fault in place. It is
    not right for a constant bit held at its other value, nor for a bit that
    reaches a reset, since both break what the constants were derived from.
    Those are judged by the plain walk.

When in doubt, a fault is kept: signals the netlist has no wire for, bits
the netlist ties straight to a constant (the readers of such a bit cannot be
told apart from the readers of any other constant), and variables that a
procedural block reads back (see enumerate.py) are never called
unobservable.
"""

from __future__ import annotations

import csv
from collections import Counter
from pathlib import Path

from . import netlist as nlmod
from .config import Config
from .enumerate import Signal, read_signals
from .netlist import AND, ANDNOT, BUF, MUX, NAND, NOR, NOT, OR, ORNOT, XNOR, XOR, Netlist

X = 2

# Two-input gates as tables indexed by a * 3 + b.
_AND = bytes([0, 0, 0, 0, 1, X, 0, X, X])
_OR = bytes([0, 1, X, 1, 1, 1, X, 1, X])
_XOR = bytes([0, 1, X, 1, 0, X, X, X, X])
_INV = bytes([1, 0, X])
_TABLES = {
    AND: _AND, OR: _OR, XOR: _XOR,
    NAND: bytes(_INV[v] for v in _AND), NOR: bytes(_INV[v] for v in _OR),
    XNOR: bytes(_INV[v] for v in _XOR),
    ANDNOT: bytes(_AND[a * 3 + _INV[b]] for a in range(3) for b in range(3)),
    ORNOT: bytes(_OR[a * 3 + _INV[b]] for a in range(3) for b in range(3)),
}

CONST = ("CONST0", "CONST1")
UNOBSERVABLE = "UNOBSERVABLE"


def _ordered(nl: Netlist) -> tuple[list, list[int]]:
    """Gates in an order in which each one's inputs are computed before it.

    Gates on a combinational loop cannot be ordered; their outputs are
    returned separately and stay unknown.
    """
    by_output = {y: i for i, (_, y, _) in enumerate(nl.gates)}
    waiting = [0] * len(nl.gates)
    readers: dict[int, list[int]] = {}
    for i, (_, _, ins) in enumerate(nl.gates):
        for b in ins:
            j = by_output.get(b)
            if j is not None:
                waiting[i] += 1
                readers.setdefault(j, []).append(i)
    ready = [i for i, n in enumerate(waiting) if n == 0]
    order = []
    while ready:
        i = ready.pop()
        order.append(nl.gates[i])
        for r in readers.get(i, ()):
            waiting[r] -= 1
            if waiting[r] == 0:
                ready.append(r)
    looped = [nl.gates[i][1] for i, n in enumerate(waiting) if n > 0]
    return order, looped


def constants(nl: Netlist) -> tuple[bytearray, int]:
    """The value of every bit (0, 1 or X), and how many flops are constant."""
    order, _ = _ordered(nl)
    val = bytearray([X]) * nl.size
    val[0], val[1] = 0, 1
    held = [f for f in nl.flops if f.value is not None]
    for f in held:
        val[f.q] = f.value
    while True:
        for op, y, ins in order:
            if op == MUX:
                s = val[ins[2]]
                if s == X:
                    a = val[ins[0]]
                    val[y] = a if a == val[ins[1]] else X
                else:
                    val[y] = val[ins[s]]
            elif op == NOT:
                val[y] = _INV[val[ins[0]]]
            elif op == BUF:
                val[y] = val[ins[0]]
            else:
                val[y] = _TABLES[op][val[ins[0]] * 3 + val[ins[1]]]
        still = []
        for f in held:
            stays = val[f.d] == f.value or (
                f.enable is not None and val[f.enable] == 1 - f.enable_on)
            # A reset that can never be active leaves the flop wherever it started.
            if stays and val[f.reset] != 1 - f.reset_on:
                still.append(f)
            else:
                val[f.q] = X
        if len(still) == len(held):
            return val, len(held)
        held = still


class _Drivers:
    """What drives each bit."""

    def __init__(self, nl: Netlist):
        self.gate = {y: (op, ins) for op, y, ins in nl.gates}
        self.flop = {f.q: f for f in nl.flops}
        self.opaque: dict[int, tuple[int, ...]] = {}
        for ins, outs in nl.opaque:
            for o in outs:
                self.opaque[o] = self.opaque.get(o, ()) + ins


def plain_cone(drv: _Drivers, start: list[int]) -> set[int]:
    """Every bit with a structural path to one of `start`."""
    seen: set[int] = set()
    todo = list(start)
    while todo:
        b = todo.pop()
        if b in seen:
            continue
        seen.add(b)
        if b in drv.gate:
            todo.extend(drv.gate[b][1])
        elif b in drv.flop:
            f = drv.flop[b]
            todo.extend(p for p in (f.d, f.clk, f.enable, f.reset) if p is not None)
        if b in drv.opaque:
            todo.extend(drv.opaque[b])
    return seen


def refined_cone(drv: _Drivers, val: bytearray, start: list[int]) -> set[int]:
    """Every non-constant bit through which a difference can reach `start`."""
    seen: set[int] = set()
    todo = list(start)
    while todo:
        b = todo.pop()
        if b in seen or val[b] != X:
            continue
        seen.add(b)
        if b in drv.gate:
            op, ins = drv.gate[b]
            if op == MUX and val[ins[2]] != X:
                todo.append(ins[val[ins[2]]])
            else:
                todo.extend(ins)
        elif b in drv.flop:
            f = drv.flop[b]
            if f.enable is None or val[f.enable] != 1 - f.enable_on:
                todo.append(f.d)
                todo.append(f.clk)
                if f.enable is not None:
                    todo.append(f.enable)
            if f.reset is not None:
                todo.append(f.reset)
        if b in drv.opaque:
            todo.extend(drv.opaque[b])
    return seen


class Analysis:
    def __init__(self, nl: Netlist):
        self.nl = nl
        self.val, self.constant_flops = constants(nl)
        drv = _Drivers(nl)
        self.plain = plain_cone(drv, nl.outputs)
        self.refined = refined_cone(drv, self.val, nl.outputs)
        self.reset_logic = plain_cone(drv, [f.reset for f in nl.flops if f.reset is not None])

    def verdict(self, b: int, sa: int, readback: bool) -> str | None:
        """The reason a fault on bit `b` has no effect, or None."""
        if b == self.nl.x:
            return None
        v = self.val[b]
        if v == sa:
            return CONST[sa]
        if b in (0, 1) or readback:
            return None
        if v != X or b in self.reset_logic:
            return None if b in self.plain else UNOBSERVABLE
        return None if b in self.refined else UNOBSERVABLE


def _bits(nl: Netlist, cfg: Config, s: Signal) -> list[int] | None:
    """The netlist bits of a signal, LSB first, or None if there is no wire for it."""
    prefix = cfg.analysis_instance + "."
    if not s.base.startswith(prefix):
        return None
    wire = nl.names.get(s.base[len(prefix):])
    if wire is None or s.lsb + s.width > len(wire):
        return None
    if s.base == s.path and len(wire) != s.width:
        return None
    return wire[s.lsb:s.lsb + s.width]


def run(cfg: Config) -> int:
    signals = [s for s in read_signals(cfg.faults_dir / "signals.csv") if s.status == "ok"]
    nl = nlmod.load(nlmod.synthesise(cfg), cfg.analysis_top)
    an = Analysis(nl)

    rows: list[tuple[str, int, int, str]] = []
    per_unit: dict[str, Counter] = {}
    unmapped: Counter = Counter()
    for s in signals:
        count = per_unit.setdefault(s.unit, Counter())
        count["faults"] += 2 * s.width
        bits = _bits(nl, cfg, s)
        declared = cfg.declared_reason(s.path)
        if bits is None:
            unmapped[f"{s.module}.{s.var}"] += s.width
            count["no wire"] += 2 * s.width
            if not declared:
                continue
        for i in range(s.width):
            for sa in (0, 1):
                # What the analysis finds comes first; what is only declared
                # (stl.toml) is said to be that.
                reason = bits and an.verdict(bits[i], sa, bool(s.readback)) or declared
                if reason:
                    rows.append((s.path, i, sa, reason))
                    count[reason] += 1

    out = cfg.faults_dir / "waive.csv"
    with open(out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["signal", "bit", "sa", "reason"])
        w.writerows(rows)

    reasons = ["CONST0", "CONST1", UNOBSERVABLE, *dict.fromkeys(d.reason for d in cfg.declared)]
    cols = ["faults", *reasons, "no wire"]
    lines = [f"analysed module: {cfg.analysis_top} ({cfg.analysis_instance} in the testbench)",
             f"netlist: {len(nl.gates)} gates, {len(nl.flops)} flops, "
             f"{an.constant_flops} of them constant",
             ""]
    if nl.opaque_types:
        lines[-1:] = ["not modelled (outputs unknown, every input matters): "
                      + ", ".join(f"{n} {t}" for t, n in sorted(nl.opaque_types.items())), ""]
    lines.append(f"{'unit':<12}" + "".join(f"{c:>14}" for c in cols) + f"{'waived %':>10}")
    total: Counter = Counter()
    for unit in [u.name for u in cfg.units if u.name in per_unit]:
        c = per_unit[unit]
        total.update(c)
        waived = sum(c[r] for r in reasons)
        lines.append(f"{unit:<12}" + "".join(f"{c[k]:>14}" for k in cols)
                     + f"{100 * waived / c['faults']:>10.1f}")
    waived = sum(total[r] for r in reasons)
    lines.append(f"{'total':<12}" + "".join(f"{total[k]:>14}" for k in cols)
                 + f"{100 * waived / max(total['faults'], 1):>10.1f}")
    lines.append("")
    lines.append("no wire: the netlist has no wire for the signal; its faults are kept.")
    for d in cfg.declared:
        lines.append(f"{d.reason}: declared in the configuration, not found by the analysis. "
                     f"{d.why}")
    if unmapped:
        lines.append("  " + ", ".join(f"{k} ({v} bits)" for k, v in unmapped.most_common(12))
                     + (" ..." if len(unmapped) > 12 else ""))
    text = "\n".join(lines) + "\n"
    (cfg.faults_dir / "waive_report.txt").write_text(text)
    print(text, end="")
    print(f"{len(rows)} faults waived, written to {out}")
    return 0


def read(path: Path) -> list[tuple[str, int, int, str]]:
    if not path.exists():
        return []
    with open(path, newline="") as f:
        return [(r["signal"], int(r["bit"]), int(r["sa"]), r["reason"])
                for r in csv.DictReader(f)]
