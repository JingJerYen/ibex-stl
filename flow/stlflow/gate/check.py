# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Is the netlist the same design as the RTL?

Not a proof: the program of the campaign is run on the RTL simulator and on
the netlist's, and the two must end alike and have the same value on every
output of the core in every cycle. It is done before each campaign, when the
RTL flow's golden simulator has been built; without it the check is skipped,
and the campaign says so.
"""

from __future__ import annotations

import tempfile
from pathlib import Path

from ..build import GOLDEN, sim_binary
from ..campaign import _run, parse_line
from ..config import Config


def against_rtl(rtl: Config, gate: Config, vmem: Path) -> bool:
    rtl_sim = sim_binary(rtl, GOLDEN)
    if not rtl_sim.exists():
        print(f"netlist not compared with the RTL: no RTL simulator at {rtl_sim} "
              f"(`make sim` builds it)", flush=True)
        return True
    vmem = vmem.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        obs = Path(tmp) / "rtl.obs"
        out, err = _run([str(rtl_sim), f"+vmem={vmem}", "--quiet", "--obs-out", str(obs)],
                        rtl.wall_timeout)
        ref = parse_line(out, "END")
        if err or not ref:
            print(f"error: the RTL simulator gave no result ({err})", flush=True)
            return False
        out, err = _run([str(sim_binary(gate, GOLDEN)), f"+vmem={vmem}", "--quiet", "--obs-ref",
                         str(obs)], gate.wall_timeout)
        end = parse_line(out, "END")
    same = (not err and end is not None and end.get("obs") == "same"
            and all(end.get(k) == ref.get(k) for k in ("result", "cycle", "signature")))
    if same:
        print(f"netlist and RTL agree on {vmem.name}: {ref['result']} after {ref['cycle']} "
              f"cycles, the core's outputs the same in every one", flush=True)
    else:
        print(f"error: the netlist does not behave like the RTL on {vmem.name}.\n"
              f"  RTL:     {ref}\n  netlist: {end or err}", flush=True)
    return same
