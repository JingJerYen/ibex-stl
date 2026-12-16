# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Find the faults that cannot have any effect, without simulating them.

The analysis runs on a gate netlist of the design (netlist.py) and gives a
fault one of these reasons, or none:

  CONST0, CONST1   The bit always has this value, so holding it there changes
                   nothing. (Holding it at the other value is another fault.)
  UNOBSERVABLE     Nothing the bit can change ever reaches an output.

Which bits are constant
    Values are 0, 1 or unknown. The inputs of the analysed module, undriven
    bits and whatever is not modelled are unknown; everything is computed
    from those, so a bit that comes out as 0 or 1 has that value whatever the
    unknown bits do. For flops it is an induction: assume every flop with a
    constant reset value never leaves it, compute, and drop the assumption
    for each flop whose next value comes out as anything else; repeat until
    none is dropped. The flops that are left stay at their reset value for
    as long as the design is reset once at the start.

    That finds what follows from one bit at a time. prove.py adds the bits
    that keep their value for a reason which takes several bits together,
    such as a state that is never entered, by the same induction done with a
    SAT solver.

Which bits are observable
    A fault makes a difference between the design with it and the design
    without. The walk starts at the fault and follows the difference forward
    through every gate and flop it can pass, to see whether it gets to an
    output. It cannot pass a gate whose other inputs fix the output: an AND
    gate with an input that is always 0, the input a multiplexer with a
    constant select does not take, the data input of a flop whose enable is
    always off.

    A constant only stops the walk while the walk has not reached that
    constant itself. This is what makes the walk right whatever the fault
    is, and however the constants were found. Every bit the walk has not
    reached has the same value in both designs, at every moment: its inputs
    are bits the walk has not reached, which are the same by the same
    argument, or bits a constant shuts out, and that constant is one the
    walk has not reached, so it has its value in the design with the fault
    as well. A fault that breaks what a constant rests on reaches that
    constant, and from then on the constant stops nothing.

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


# What a walk knows about an input of a gate: always 0, always 1, the same in
# both designs, or possibly different (the walk has reached it).
_SAME, _DIFF = 2, 3

_FUNCTIONS = {
    AND: lambda a, b: a & b, OR: lambda a, b: a | b, XOR: lambda a, b: a ^ b,
    XNOR: lambda a, b: 1 - (a ^ b), NAND: lambda a, b: 1 - (a & b),
    NOR: lambda a, b: 1 - (a | b), ANDNOT: lambda a, b: a & (1 - b),
    ORNOT: lambda a, b: a | (1 - b), NOT: lambda a: 1 - a, BUF: lambda a: a,
    MUX: lambda a, b, s: b if s else a,
}
_passes: dict[tuple, bool] = {}


def passes(op: int, known: tuple[int, ...]) -> bool:
    """Can the output of a gate differ between the two designs?

    `known` has 0, 1, _SAME or _DIFF for each input. The output cannot
    differ if, whatever the inputs that are the same in both designs are, the
    inputs that may differ do not matter.
    """
    key = (op, known)
    hit = _passes.get(key)
    if hit is None:
        fn = _FUNCTIONS[op]
        same = [i for i, k in enumerate(known) if k == _SAME]
        diff = [i for i, k in enumerate(known) if k == _DIFF]
        hit = False
        for m in range(1 << len(same)):
            ins = list(known)
            for j, i in enumerate(same):
                ins[i] = m >> j & 1
            outs = set()
            for n in range(1 << len(diff)):
                for j, i in enumerate(diff):
                    ins[i] = n >> j & 1
                outs.add(fn(*ins))
            hit = hit or len(outs) > 1
        _passes[key] = hit
    return hit


class Analysis:
    """`val` gives the bits that are constant: those of constants(), or those
    with the ones prove.py adds."""

    def __init__(self, nl: Netlist, val: bytearray | None = None):
        self.nl = nl
        ternary, self.constant_flops = constants(nl)
        self.val = ternary if val is None else val
        self.gate = {y: (op, ins) for op, y, ins in nl.gates}
        self.flop = {f.q: f for f in nl.flops}
        self.opaque: dict[int, tuple[int, ...]] = {}    # output -> the inputs of its cell
        # Who reads each bit: the outputs of the gates, flops and other cells.
        self.readers: dict[int, list[int]] = {}
        for _, y, ins in nl.gates:
            for b in set(ins):
                self.readers.setdefault(b, []).append(y)
        for f in nl.flops:
            for b in {f.d, f.clk, f.enable, f.reset} - {None}:
                self.readers.setdefault(b, []).append(f.q)
        for ins, outs in nl.opaque:
            for o in outs:
                self.opaque[o] = self.opaque.get(o, ()) + ins
            for b in set(ins):
                self.readers.setdefault(b, []).extend(outs)
        self.outputs = set(nl.outputs)
        self.live = self._live()
        self._hidden: dict[int, bool] = {}

    def _known(self, b: int, reached) -> int:
        if b in reached:
            return _DIFF
        return _SAME if b == self.nl.x else self.val[b]

    def _flop_passes(self, f, d: int, clk: int, enable: int, reset: int) -> bool:
        """Can a flop differ between the two designs? The arguments say what
        is known about its pins, as for passes()."""
        if reset == _DIFF:
            return True
        if enable == 1 - f.enable_on:
            return False                    # it never loads, in either design
        if _DIFF not in (d, clk, enable):
            return False
        v = self.val[f.q]
        if v == X:
            return True
        # The flop is a constant: whenever it loads, it loads the value it has.
        # A difference on the clock or the enable only changes when it loads,
        # as long as what it would load is the same in both designs.
        return d != v and (d == _DIFF or enable == _DIFF)

    def _enters(self, y: int, reached) -> bool:
        """Does a difference on the bits in `reached` get to bit `y`?"""
        if y in self.gate:
            op, ins = self.gate[y]
            if passes(op, tuple(self._known(b, reached) for b in ins)):
                return True
        elif y in self.flop:
            f = self.flop[y]
            if self._flop_passes(
                    f, self._known(f.d, reached), self._known(f.clk, reached),
                    f.enable_on if f.enable is None else self._known(f.enable, reached),
                    _SAME if f.reset is None else self._known(f.reset, reached)):
                return True
        return any(b in reached for b in self.opaque.get(y, ()))

    def _live(self) -> set[int]:
        """The bits from which a difference gets to an output if every
        constant holds. A fault on one of them is never unobservable: with a
        constant broken, a difference only gets further."""
        seen: set[int] = set()
        todo = list(self.outputs)
        while todo:
            y = todo.pop()
            if y in seen:
                continue
            seen.add(y)
            if y in self.gate:
                todo.extend(b for b in self.gate[y][1] if self._enters(y, (b,)))
            elif y in self.flop:
                f = self.flop[y]
                todo.extend(b for b in (f.d, f.clk, f.enable, f.reset)
                            if b is not None and self._enters(y, (b,)))
            todo.extend(self.opaque.get(y, ()))
        return seen

    def hidden(self, start: list[int]) -> bool:
        """True if a difference on the bits of `start` never gets to an output."""
        key = start[0] if len(start) == 1 else None
        if key in self._hidden:
            return self._hidden[key]
        reached: set[int] = set()
        todo = list(start)
        result = True
        while todo:
            b = todo.pop()
            if b in reached:
                continue
            if b in self.live:
                result = False
                break
            reached.add(b)
            # Every reader is looked at again: `b` may be what kept another
            # difference out of it.
            todo.extend(y for y in self.readers.get(b, ()) if y not in reached
                        and self._enters(y, reached))
        if result:
            # What a part of the difference reaches, the whole reaches too.
            for b in reached:
                self._hidden[b] = True
        elif key is not None:
            self._hidden[key] = False
        return result

    def verdict(self, b: int, sa: int, readback: bool) -> str | None:
        """The reason a fault on bit `b` has no effect, or None."""
        if b == self.nl.x:
            return None
        if self.val[b] == sa:
            return CONST[sa]
        if b in (0, 1) or readback:
            return None
        return UNOBSERVABLE if self.hidden([b]) else None

    def pin_verdict(self, b: int, sa: int, port: int | str, outs: list[int]) -> str | None:
        """The same for a fault that only one cell sees: on its input `port`,
        which reads bit `b`. `outs` are the outputs of the cell, and `port`
        is the number of the input for a gate and the name of the pin for
        any other cell."""
        if b != self.nl.x and self.val[b] == sa:
            return CONST[sa]
        y = outs[0] if outs else None
        if y in self.gate and isinstance(port, int):
            op, ins = self.gate[y]
            known = tuple(_DIFF if i == port else self._known(x, ()) for i, x in enumerate(ins))
            if not passes(op, known):
                return UNOBSERVABLE
        elif y in self.flop and port in ("D", "C", "E"):
            f = self.flop[y]
            pins = {"D": self._known(f.d, ()), "C": self._known(f.clk, ()),
                    "E": f.enable_on if f.enable is None else self._known(f.enable, ())}
            pins[port] = _DIFF
            if not self._flop_passes(f, pins["D"], pins["C"], pins["E"], _SAME):
                return UNOBSERVABLE
        elif y in self.flop and port == "R":
            # Held in reset, a flop has the value it would have had anyway.
            f = self.flop[y]
            if sa == f.reset_on and f.value is not None and self.val[f.q] == f.value:
                return UNOBSERVABLE
        return UNOBSERVABLE if self.hidden(list(outs)) else None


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
    from . import prove
    val, proof = prove.run(nl, cfg, cfg.build / "analysis")
    an = Analysis(nl, val)

    rows: list[tuple[str, int, int, str]] = []
    per_unit: dict[str, Counter] = {}
    unmapped: Counter = Counter()
    for s in signals:
        count = per_unit.setdefault(s.unit, Counter())
        count["faults"] += 2 * s.width
        bits = _bits(nl, cfg, s)
        if bits is None:
            unmapped[f"{s.module}.{s.var}"] += s.width
            count["no wire"] += 2 * s.width
            continue
        for i, b in enumerate(bits):
            for sa in (0, 1):
                reason = an.verdict(b, sa, bool(s.readback))
                if reason:
                    rows.append((s.path, i, sa, reason))
                    count[reason] += 1

    out = cfg.faults_dir / "waive.csv"
    with open(out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["signal", "bit", "sa", "reason"])
        w.writerows(rows)

    cols = ["faults", "CONST0", "CONST1", UNOBSERVABLE, "no wire"]
    lines = [f"analysed module: {cfg.analysis_top} ({cfg.analysis_instance} in the testbench)",
             f"netlist: {len(nl.gates)} gates, {len(nl.flops)} flops, "
             f"{an.constant_flops} of them constant"]
    if nl.opaque_types:
        lines.append("not modelled (outputs unknown, every input matters): "
                     + ", ".join(f"{n} {t}" for t, n in sorted(nl.opaque_types.items())))
    lines += [proof[-1], ""]
    lines.append(f"{'unit':<12}" + "".join(f"{c:>14}" for c in cols) + f"{'waived %':>10}")
    total: Counter = Counter()
    for unit in [u.name for u in cfg.units if u.name in per_unit]:
        c = per_unit[unit]
        total.update(c)
        waived = c["CONST0"] + c["CONST1"] + c[UNOBSERVABLE]
        lines.append(f"{unit:<12}" + "".join(f"{c[k]:>14}" for k in cols)
                     + f"{100 * waived / c['faults']:>10.1f}")
    waived = total["CONST0"] + total["CONST1"] + total[UNOBSERVABLE]
    lines.append(f"{'total':<12}" + "".join(f"{total[k]:>14}" for k in cols)
                 + f"{100 * waived / max(total['faults'], 1):>10.1f}")
    lines.append("")
    lines.append("no wire: the netlist has no wire for the signal; its faults are kept.")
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
