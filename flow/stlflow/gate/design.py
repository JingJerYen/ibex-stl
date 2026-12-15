# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The gate netlist: its cells with the instance each belongs to, and Verilog
of it in which chosen pins can be stuck.

How a pin is stuck
    The Verilog has two vectors with one bit per chosen pin, `sa1` (all 0)
    and `sa0_n` (all 1), and the pin is wired as

        (net | sa1[i]) & sa0_n[i]

    so it is at 1 while sa1[i] is 1 and at 0 while sa0_n[i] is 0. Nothing in
    the design changes the vectors. They are forceable, and the simulator
    injects a fault by forcing one bit of one of them, exactly as it forces a
    signal of the RTL. An input pin is stuck where it enters the cell, so the
    other readers of the net see the right value; an output pin is stuck
    where it leaves the cell, so every reader sees the stuck one.

    Making each pin's net forceable instead would need no rewriting, but a
    Verilator model slows down with the number of forceable signals (see
    doc/forceable.md), and a net cannot tell one reader from another.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from pathlib import Path

_GATE = re.compile(r"^\$_(AND|NAND|OR|NOR|XOR|XNOR|ANDNOT|ORNOT|NOT|BUF|MUX)_$")
_STORAGE = re.compile(r"^\$_(S?DFFC?E?|ALDFFE?|DLATCH)_[NP01]+_$")
_IDENT = re.compile(r"^[A-Za-z_]\w*$")


@dataclass
class Cell:
    name: str        # below the top module: u_top.u_ibex_core.ex_block_i.alu_i.U123
    instance: str    # the module instance it is in: u_top.u_ibex_core.ex_block_i.alu_i
    type: str        # Yosys's cell type: $_NAND_
    pins: list[tuple[str, bool, object]]   # port, is an output, the bit it connects to

    @property
    def storage(self) -> bool:
        return bool(_STORAGE.match(self.type))


@dataclass
class Design:
    top: str
    ports: list[tuple[str, str, int, list]]   # name, direction, index of bit 0, bits
    cells: list[Cell]
    modules: dict[str, str]                   # instance -> the RTL module it is an instance of


def _instances(path: Path, top: str) -> tuple[dict[str, str], dict[str, set[str]]]:
    """Walk the hierarchy Yosys kept until flattening. For every instance
    path: the module it is an instance of, and the names of its ports."""
    with open(path) as f:
        modules = json.load(f)["modules"]
    found = {"": top}
    ports = {"": set(modules[top]["ports"])}

    def walk(module: str, prefix: str) -> None:
        for name, cell in modules[module]["cells"].items():
            if cell["type"] in modules:
                inst = f"{prefix}{name}"
                # The frontend names a module after its instance as well:
                # ibex_alu$stl_core.u_top.u_ibex_core.ex_block_i.alu_i
                found[inst] = cell["type"].lstrip("\\").split("$")[0] or cell["type"]
                ports[inst] = set(modules[cell["type"]]["ports"])
                walk(cell["type"], inst + ".")

    walk(top, "")
    return found, ports


def load(netlist: Path, hierarchy: Path, top: str) -> Design:
    with open(netlist) as f:
        module = json.load(f)["modules"][top]

    modules, module_ports = _instances(hierarchy, top)

    def owner(name: str) -> tuple[str, str]:
        """Split a flattened name into the instance it is in and the rest,
        which may go on through generate blocks: g_rf_flops[3].rf_reg_q."""
        parts = name.split(".")
        for n in range(len(parts) - 1, 0, -1):
            if ".".join(parts[:n]) in modules:
                return ".".join(parts[:n]), ".".join(parts[n:])
        return "", name

    # Public names of the bits, to call a flop after the register it is. A
    # bit has several where the register is also an output of its module.
    named: dict[int, list[tuple[str, tuple, str]]] = {}
    for name, net in module["netnames"].items():
        if net.get("hide_name"):
            continue
        inst, leaf = owner(name)
        bits = net["bits"]
        for i, b in enumerate(bits):
            if isinstance(b, int):
                at = net.get("offset", 0) + (len(bits) - 1 - i if net.get("upto") else i)
                # The order of preference: called `_q`, as the lowRISC style
                # calls what a flop holds; not a port; in the fewest scopes.
                rank = (not leaf.endswith("_q"), leaf in module_ports[inst], leaf.count("."), leaf)
                named.setdefault(b, []).append((inst, rank, f"{leaf}_reg[{at}]" if len(bits) > 1
                                                else f"{leaf}_reg"))

    cells = []
    unknown: dict[str, int] = {}
    taken: set[str] = set()
    for name, c in module["cells"].items():
        typ = c["type"]
        if not (_GATE.match(typ) or _STORAGE.match(typ)):
            unknown[typ] = unknown.get(typ, 0) + 1
            continue
        hdl = c.get("attributes", {}).get("hdlname", "").split()
        inst = ".".join(hdl[:-1]) if hdl else name.rpartition(".")[0]
        pins = [(port, c["port_directions"][port] == "output", bits[0])
                for port, bits in c["connections"].items()]
        if _STORAGE.match(typ):
            q = next((b for port, out, b in pins if out), None)
            regs = sorted((rank, reg) for i, rank, reg in named.get(q, []) if i == inst)
            if regs and f"{inst}.{regs[0][1]}" not in taken:
                name = f"{inst}.{regs[0][1]}"
        taken.add(name)
        cells.append(Cell(name=name, instance=inst, type=typ, pins=pins))
    if unknown:
        raise RuntimeError("the netlist has cells the gate-level flow does not know: "
                           + ", ".join(f"{n} {t}" for t, n in sorted(unknown.items())))
    # Instance by instance, in the order Yosys left them.
    order = {inst: i for i, inst in enumerate(dict.fromkeys(c.instance for c in cells))}
    cells.sort(key=lambda c: order[c.instance])

    ports = []
    for name, p in module["ports"].items():
        if not _IDENT.match(name) or p.get("upto"):
            raise RuntimeError(f"port {name} of {top}: not a plain [msb:lsb] port")
        ports.append((name, p["direction"], p.get("offset", 0), p["bits"]))
    return Design(top=top, ports=ports, cells=cells, modules=modules)


def _net(b) -> str:
    return f"n{b}" if isinstance(b, int) else f"1'b{b}"


def write_verilog(design: Design, path: Path, sites: dict[tuple[int, str], int]) -> None:
    """Write the netlist; `sites` maps (index of a cell, port) to the bit of
    the stuck-at vectors that sticks that pin."""
    k = len(sites)

    def stuck(expr: str, cell: int, port: str) -> str:
        i = sites.get((cell, port))
        return expr if i is None else f"(({expr} | sa1[{i}]) & sa0_n[{i}])"

    nets: set[int] = set()
    body = []
    for name, direction, lsb, bits in design.ports:
        for i, b in enumerate(bits):
            sel = f"{name}[{lsb + i}]" if len(bits) > 1 or lsb else name
            if direction == "input":
                nets.add(b)
                body.append(f"  assign n{b} = {sel};")
            else:
                body.append(f"  assign {sel} = {_net(b)};")
    for ci, cell in enumerate(design.cells):
        conns = []
        for port, output, b in cell.pins:
            if isinstance(b, int):
                nets.add(b)
            if not output:
                conns.append(f".{port}({stuck(_net(b), ci, port)})")
            elif (ci, port) in sites:
                body.append(f"  wire o{ci}{port};")
                body.append(f"  assign n{b} = {stuck(f'o{ci}{port}', ci, port)};")
                conns.append(f".{port}(o{ci}{port})")
            else:
                conns.append(f".{port}(n{b})")
        body.append(f"  \\{cell.type} \\{cell.name} ({', '.join(conns)});")

    with open(path, "w") as f:
        f.write("// Generated by stlflow gate. Do not edit.\n"
                f"// {design.top} as a netlist of {len(design.cells)} cells")
        f.write(f"; {k} of their pins can be stuck:\n// pin i is at 1 while sa1[i] is 1, and "
                f"at 0 while sa0_n[i] is 0.\n" if k else ".\n")
        # The testbench sets the parameters of the RTL module. The netlist has
        # the values it was synthesised with, which are the module's defaults.
        f.write(f"module {design.top} #(\n  parameter logic [31:0] BootAddr = '0\n) (\n")
        decls = []
        for name, direction, lsb, bits in design.ports:
            rng = f"[{lsb + len(bits) - 1}:{lsb}] " if len(bits) > 1 or lsb else ""
            decls.append(f"  {direction:<6} wire {rng}{name}")
        f.write(",\n".join(decls) + "\n);\n")
        if k:
            for vec, fill in (("sa1", "1'b0"), ("sa0_n", "1'b1")):
                f.write(f"  wire [{k - 1}:0] {vec} /* verilator public_flat_rw */ "
                        f"/* verilator forceable */;\n"
                        f"  assign {vec} = {{{k}{{{fill}}}}};\n")
        f.writelines(f"  wire n{b};\n" for b in sorted(nets))
        f.write("\n".join(body) + "\nendmodule\n")
