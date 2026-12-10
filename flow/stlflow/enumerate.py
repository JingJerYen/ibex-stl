# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""List the fault sites of the design: every bit of every net and variable.

The design is elaborated with pyslang, so the list follows the parameters the
testbench sets: generate branches that are not selected contribute nothing.

One row of the result is one *signal*: a net or variable, or one element of an
unpacked array. A signal of width w stands for 2*w faults, each bit stuck at 0
and at 1. Bits are numbered from 0 at the least significant end of the signal
as a flat vector, whatever range or struct it was declared with.

Two more things are recorded for the fault analysis (see waive.py):

  base, lsb   the variable the signal belongs to and where its bit 0 lies in
              that variable taken as one flat vector, which is how a
              synthesis tool sees an unpacked array;
  readback    the variable is assigned with `=` in a procedural block that
              also reads it. A netlist wires the readers of such a variable
              to the logic behind the intermediate value, not to the
              variable, while a simulator that forces the variable makes
              those readers see the forced value. So a netlist cannot tell
              what a fault on it reaches.
"""

from __future__ import annotations

import csv
import fnmatch
import os
from dataclasses import dataclass
from pathlib import Path

import pyslang as ps

from .config import Config

FIELDS = ["path", "module", "var", "width", "kind", "type", "unit", "status", "base", "lsb",
          "readback"]


@dataclass
class Signal:
    path: str      # below the testbench top, e.g. u_top.u_ibex_core.pc_id
    module: str    # the module definition that declares it
    var: str       # its name in that module, without index
    width: int
    kind: str      # net | var
    type: str
    unit: str
    status: str    # ok | excluded | skipped:<reason>
    base: str = ""  # path of the whole variable; differs from path for array elements
    lsb: int = 0    # position of bit 0 within the variable as one flat vector
    readback: int = 0


def _elaborate(cfg: Config) -> ps.ast.Compilation:
    os.environ["IBEX_ROOT"] = str(cfg.ibex_root)
    driver = ps.driver.Driver()
    driver.addStandardArgs()
    args = ["slang", "-f", str(cfg.flist), *map(str, cfg.testbench), "--top", cfg.top,
            "-Wno-everything", *(f"-D{d}" for d in cfg.defines)]
    if not (driver.parseCommandLine(" ".join(args)) and driver.processOptions()
            and driver.parseAllSources()):
        raise RuntimeError("pyslang could not read the design")
    comp = driver.createCompilation()
    errors = [d for d in comp.getAllDiagnostics() if d.isError()]
    if errors:
        text = ps.DiagnosticEngine.reportAll(driver.sourceManager, errors)
        raise RuntimeError(f"the design does not elaborate:\n{text}")
    return comp


def _elements(path: str, typ, lsb: int = 0) -> list[tuple[str, object, int]]:
    """Split an unpacked array into its elements; anything else is one element.

    Returns (path, type, lsb) per element. As a flat vector an array has its
    right-hand element at the bottom, like the bits of a packed vector.
    """
    typ = typ.canonicalType
    if not typ.isUnpackedArray:
        return [(path, typ, lsb)]
    if typ.kind != ps.ast.SymbolKind.FixedSizeUnpackedArrayType:
        return [(path, None, lsb)]  # dynamic array, queue: no fixed set of elements
    rng = typ.range
    lo, hi = sorted((rng.left, rng.right))
    step = typ.elementType.bitstreamWidth
    out: list[tuple[str, object, int]] = []
    for i in range(lo, hi + 1):
        out.extend(_elements(f"{path}[{i}]", typ.elementType, lsb + abs(i - rng.right) * step))
    return out


def _lhs_roots(expr) -> list:
    """The variables an assignment's left-hand side writes to."""
    kinds = ps.ast.ExpressionKind
    if expr.kind in (kinds.NamedValue, kinds.HierarchicalValue):
        return [expr.symbol]
    if expr.kind in (kinds.ElementSelect, kinds.RangeSelect, kinds.MemberAccess):
        return _lhs_roots(expr.value)
    if expr.kind == kinds.Concatenation:
        return [s for op in expr.operands for s in _lhs_roots(op)]
    if expr.kind == kinds.Conversion:
        return _lhs_roots(expr.operand)
    return []


def _readback(block) -> set[str]:
    """Variables a procedural block assigns with `=` and also reads."""
    kinds = ps.ast.ExpressionKind
    written: dict[str, int] = {}   # as the target of a plain blocking assignment
    mentioned: dict[str, int] = {}
    always: set[str] = set()

    def visit(node):
        if not isinstance(node, ps.ast.Expression):
            return
        if node.kind == kinds.Assignment and not node.isNonBlocking:
            for sym in _lhs_roots(node.left):
                path = sym.hierarchicalPath
                written[path] = written.get(path, 0) + 1
                if node.op is not None:  # `x |= y` reads x
                    always.add(path)
        elif node.kind in (kinds.NamedValue, kinds.HierarchicalValue):
            path = node.symbol.hierarchicalPath
            mentioned[path] = mentioned.get(path, 0) + 1

    block.visit(visit)
    # Every write mentions the variable once; anything beyond that is a read.
    return {p for p, n in written.items() if p in always or mentioned.get(p, 0) > n}


def enumerate_signals(cfg: Config) -> list[Signal]:
    comp = _elaborate(cfg)
    kinds = ps.ast.SymbolKind
    prefix = f"{cfg.top}.{cfg.scope}."
    strip = len(cfg.top) + 1
    signals: list[Signal] = []
    readback: set[str] = set()

    def visit(sym):
        if not isinstance(sym, ps.ast.Symbol):
            return None
        kind = sym.kind
        if kind == kinds.GenerateBlock and sym.isUninstantiated:
            return ps.ast.VisitAction.Skip
        # Locals of functions and procedural blocks are not signals.
        if kind == kinds.ProceduralBlock:
            readback.update(_readback(sym))
            return ps.ast.VisitAction.Skip
        if kind in (kinds.Subroutine, kinds.StatementBlock):
            return ps.ast.VisitAction.Skip
        if kind not in (kinds.Variable, kinds.Net):
            return None
        full = sym.hierarchicalPath
        if not full.startswith(prefix):
            return None
        module = sym.parentScope.containingInstance.definition.name
        for path, typ, lsb in _elements(full[strip:], sym.type):
            if typ is None or not typ.isIntegral:
                status, width = "skipped:type", 0
            elif any(fnmatch.fnmatchcase(path, pat) for pat in cfg.exclude):
                status, width = "excluded", typ.bitstreamWidth
            else:
                status, width = "ok", typ.bitstreamWidth
            signals.append(Signal(path=path, module=module, var=sym.name, width=width,
                                  kind="net" if kind == kinds.Net else "var",
                                  type=str(sym.type), unit=cfg.unit_of(path), status=status,
                                  base=full[strip:], lsb=lsb))
        return None

    comp.getRoot().visit(visit)
    for s in signals:
        s.readback = int(f"{cfg.top}.{s.base}" in readback)
    return signals


def write_signals(signals: list[Signal], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(FIELDS)
        for s in signals:
            w.writerow([getattr(s, k) for k in FIELDS])


def read_signals(path: Path) -> list[Signal]:
    with open(path, newline="") as f:
        return [Signal(**{**row, "width": int(row["width"]), "lsb": int(row["lsb"]),
                          "readback": int(row["readback"])}) for row in csv.DictReader(f)]


def summary(signals: list[Signal]) -> str:
    units: dict[str, list[int]] = {}
    for s in signals:
        if s.status == "ok":
            n = units.setdefault(s.unit, [0, 0])
            n[0] += 1
            n[1] += s.width
    lines = [f"{'unit':<14}{'signals':>9}{'bits':>9}{'faults':>9}"]
    tot_s = tot_b = 0
    for name, (n, bits) in units.items():
        lines.append(f"{name:<14}{n:>9}{bits:>9}{2 * bits:>9}")
        tot_s += n
        tot_b += bits
    lines.append(f"{'total':<14}{tot_s:>9}{tot_b:>9}{2 * tot_b:>9}")
    other = {}
    for s in signals:
        if s.status != "ok":
            other[s.status] = other.get(s.status, 0) + 1
    for status, n in sorted(other.items()):
        lines.append(f"left out, {status}: {n} signals")
    return "\n".join(lines)
