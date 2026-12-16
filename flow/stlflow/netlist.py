# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The design as a netlist of single-bit gates, made by Yosys.

Yosys reads the RTL through its slang frontend, flattens it and maps every
word-level cell to gates. Nothing is optimised: the netlist has the structure
of the RTL, and wires keep their hierarchical RTL names.

It has to be the design the simulator runs, also with a fault in it. There is
one thing Yosys takes for granted that a fault can break; see _in_order.

Every bit of the netlist is a small integer. 0 and 1 are the constants, and
one more id (Netlist.x) stands for every bit that is undriven or `x`.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

from .config import Config

# So that Yosys sees the design the simulator sees: keep what is inside
# `synthesis translate_off`, do not define SYNTHESIS.
_SLANG_ARGS = ["-Wnone", "--ignore-timing", "--ignore-initial", "--ignore-assertions",
               "--no-default-translate-off-format", "--no-synthesis-define"]

# Gates: type -> names of the input ports, in the order ops are evaluated with.
AND, OR, XOR, XNOR, NOT, BUF, MUX, NAND, NOR, ANDNOT, ORNOT = range(11)
_GATES = {
    "$_AND_": (AND, "AB"), "$_OR_": (OR, "AB"), "$_XOR_": (XOR, "AB"),
    "$_XNOR_": (XNOR, "AB"), "$_NAND_": (NAND, "AB"), "$_NOR_": (NOR, "AB"),
    "$_ANDNOT_": (ANDNOT, "AB"), "$_ORNOT_": (ORNOT, "AB"),
    "$_NOT_": (NOT, "A"), "$_BUF_": (BUF, "A"), "$_MUX_": (MUX, "ABS"),
}

_PLAIN_FF = re.compile(r"^\$_DFF_[NP]_$")                         # C D Q
_ENABLE_FF = re.compile(r"^\$_DFFE_[NP]([NP])_$")                 # C D E Q
_RESET_FF = re.compile(r"^\$_S?DFF_[NP]([NP])([01])_$")           # C R D Q
_RESET_ENABLE_FF = re.compile(r"^\$_(?:DFFE|SDFFE|SDFFCE)_[NP]([NP])([01])([NP])_$")  # C R D E Q
_LOAD_FF = re.compile(r"^\$_ALDFF_[NP]([NP])_$")                  # C L AD D Q
_LOAD_ENABLE_FF = re.compile(r"^\$_ALDFFE_[NP]([NP])([NP])_$")    # C L AD D E Q


@dataclass
class Flop:
    q: int
    d: int
    clk: int
    enable: int | None = None    # the flop loads D only while this is `enable_on`
    enable_on: int = 1
    reset: int | None = None     # the net that puts the flop at `value` while it is `reset_on`
    reset_on: int = 1
    value: int | None = None     # where a reset leaves it, if that is a constant


@dataclass
class Netlist:
    x: int = 0                                   # id of the unknown bit
    size: int = 0                                # ids are 0 .. size-1
    gates: list[tuple[int, int, tuple[int, ...]]] = field(default_factory=list)  # op, y, inputs
    flops: list[Flop] = field(default_factory=list)
    # Anything else that drives bits: its outputs are unknown, every input matters.
    opaque: list[tuple[tuple[int, ...], tuple[int, ...]]] = field(default_factory=list)
    opaque_types: dict[str, int] = field(default_factory=dict)
    names: dict[str, list[int]] = field(default_factory=dict)   # wire -> bits, LSB first
    inputs: list[int] = field(default_factory=list)
    outputs: list[int] = field(default_factory=list)


def _prepare_sources(cfg: Config, out_dir: Path) -> list[Path]:
    """Copies of the files the frontend cannot read as they are, fixed up."""
    fixed = []
    for i, rw in enumerate(cfg.rewrites):
        text = rw.file.read_text()
        if text.count(rw.find) != 1:
            raise RuntimeError(
                f"[[analysis.rewrite]] for {rw.file}: the text to replace occurs "
                f"{text.count(rw.find)} times, expected once. If the file no longer needs "
                f"the fix, remove the entry from the configuration.")
        dst = out_dir / "rewritten" / f"{i}_{rw.file.name}"
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(text.replace(rw.find, rw.replace))
        fixed.append(dst)
    return fixed


_QUALIFIER = re.compile(r"\b(?:unique0?|priority)\s+(?=(?:case[xz]?|if)\b)")
_FLIST_PATH = re.compile(r"\$\{IBEX_ROOT\}/([^\s+]+)")


def _in_order(cfg: Config, out_dir: Path, rewritten: list[Path]) -> Path:
    """A copy of the sources without `unique` and `priority`; returns its root.

    `unique case` promises that no two branches apply at once, and Yosys uses
    the promise: it may test the branches in any order, or drop one that does
    what the default does. In the fault-free core the promise holds. A stuck
    select signal breaks it. The simulator then takes the first branch that
    applies, and so must the netlist, or a fault that does have an effect is
    found to have none.
    """
    tree = out_dir / "sources"
    shutil.rmtree(tree, ignore_errors=True)
    for name in dict.fromkeys(_FLIST_PATH.findall(cfg.flist.read_text())):
        path = cfg.ibex_root / name
        for src in sorted((path if path.is_dir() else path.parent).glob("*.*v*")):
            dst = tree / src.relative_to(cfg.ibex_root)
            if src.suffix in (".sv", ".svh", ".v", ".vh") and not dst.exists():
                dst.parent.mkdir(parents=True, exist_ok=True)
                dst.write_text(_QUALIFIER.sub("", src.read_text()))
    for path in rewritten:
        path.write_text(_QUALIFIER.sub("", path.read_text()))
    return tree


def synthesise(cfg: Config) -> Path:
    """Run Yosys; returns the path of the netlist it wrote."""
    out_dir = cfg.build / "analysis"
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / "netlist.json"
    # A file named on the command line wins over the same module found
    # through the library directories of the file list.
    rewritten = _prepare_sources(cfg, out_dir)
    sources = [*rewritten, *cfg.testbench[:-1]]
    read = ["read_slang", *map(str, sources), "-f", str(cfg.flist), "--top", cfg.analysis_top,
            *(a for d in cfg.defines for a in ("-D", d)), *_SLANG_ARGS]
    script = out_dir / "netlist.ys"
    script.write_text("\n".join([
        " ".join(read),
        f"hierarchy -top {cfg.analysis_top}",
        "proc",
        "flatten",
        "techmap",
        f"write_json {out}",
        "",
    ]))
    log = out_dir / "netlist.yosys.log"
    env = {**os.environ, "IBEX_ROOT": str(_in_order(cfg, out_dir, rewritten))}
    try:
        rc = subprocess.run([cfg.yosys, "-q", "-l", str(log), str(script)], env=env,
                            capture_output=True, text=True).returncode
    except FileNotFoundError:
        raise RuntimeError(
            f"cannot run '{cfg.yosys}'. The analysis needs Yosys with the slang frontend "
            f"(OSS CAD Suite); set $YOSYS or `yosys` in [analysis].") from None
    if rc != 0:
        raise RuntimeError(f"yosys failed, see {log}")
    return out


def load(path: Path, top: str) -> Netlist:
    with open(path) as f:
        module = json.load(f)["modules"][top]

    top_id = 1
    for cell in module["cells"].values():
        for bits in cell["connections"].values():
            for b in bits:
                if isinstance(b, int) and b > top_id:
                    top_id = b
    for net in module["netnames"].values():
        for b in net["bits"]:
            if isinstance(b, int) and b > top_id:
                top_id = b
    nl = Netlist(x=top_id + 1, size=top_id + 2)

    def bit(b) -> int:
        if isinstance(b, int):
            return b
        return 0 if b == "0" else 1 if b == "1" else nl.x

    def pin(cell: dict, name: str) -> int:
        return bit(cell["connections"][name][0])

    for cell in module["cells"].values():
        typ = cell["type"]
        if typ in _GATES:
            op, ports = _GATES[typ]
            nl.gates.append((op, pin(cell, "Y"), tuple(pin(cell, p) for p in ports)))
            continue
        flop = None
        if _PLAIN_FF.match(typ):
            flop = Flop(q=pin(cell, "Q"), d=pin(cell, "D"), clk=pin(cell, "C"))
        elif m := _ENABLE_FF.match(typ):
            flop = Flop(q=pin(cell, "Q"), d=pin(cell, "D"), clk=pin(cell, "C"),
                        enable=pin(cell, "E"), enable_on=int(m[1] == "P"))
        elif m := _RESET_FF.match(typ):
            flop = Flop(q=pin(cell, "Q"), d=pin(cell, "D"), clk=pin(cell, "C"),
                        reset=pin(cell, "R"), reset_on=int(m[1] == "P"), value=int(m[2]))
        elif m := _RESET_ENABLE_FF.match(typ):
            flop = Flop(q=pin(cell, "Q"), d=pin(cell, "D"), clk=pin(cell, "C"),
                        reset=pin(cell, "R"), reset_on=int(m[1] == "P"), value=int(m[2]),
                        enable=pin(cell, "E"), enable_on=int(m[3] == "P"))
        elif (m := _LOAD_FF.match(typ)) or (m := _LOAD_ENABLE_FF.match(typ)):
            # Loads AD while L is active: a reset, when AD is a constant.
            ad = pin(cell, "AD")
            flop = Flop(q=pin(cell, "Q"), d=pin(cell, "D"), clk=pin(cell, "C"),
                        reset=pin(cell, "L"), reset_on=int(m[1] == "P"),
                        value=ad if ad in (0, 1) else None)
            if ad not in (0, 1):
                # The loaded value is logic too; it reaches Q like D does.
                nl.opaque.append(((ad,), (flop.q,)))
            if "E" in cell["connections"]:
                flop.enable, flop.enable_on = pin(cell, "E"), int(m[2] == "P")
        if flop is not None:
            nl.flops.append(flop)
            continue
        ins, outs = [], []
        for port, bits in cell["connections"].items():
            (outs if cell["port_directions"].get(port) == "output" else ins).extend(map(bit, bits))
        if outs:
            nl.opaque.append((tuple(ins), tuple(outs)))
            nl.opaque_types[typ] = nl.opaque_types.get(typ, 0) + 1

    for name, net in module["netnames"].items():
        if not net.get("hide_name"):
            nl.names[name] = [bit(b) for b in net["bits"]]
    for port in module["ports"].values():
        bits = [bit(b) for b in port["bits"]]
        (nl.outputs if port["direction"] == "output" else nl.inputs).extend(bits)
    return nl
