# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""A workbook for a failure-mode analysis (FMEDA), from one gate-level campaign.

The campaign gives what can be measured: for each part of the core, how many
cells it is made of, and what happened to its faults. Everything else in an
FMEDA is the integrator's: the failure rate, what is safety related, what is
safe, what other mechanisms there are. The workbook has cells for that, and
formulas that go from both to the metrics of ISO 26262-5. Python writes the
measured numbers and the formulas, and calculates no metric itself.

    Read me         what it is, how to fill it in, the colours
    Inputs          what holds for the whole core
    Metrics         SPFM, LFM, the contribution to PMHF, the targets, the checks
    Parts           one row per part of the core, and one for transient faults
    Other hardware  rows for what is not the core, the safety mechanisms first
    Instances       the measured rows, one per instance as in the gate report
    Sources         where the numbers come from, and what they do not cover

The parts are those of [[gate.part]] in stl.toml. See doc/fmeda.md for the
formulas.
"""

from __future__ import annotations

import csv
import datetime
import hashlib
import os
import re
import subprocess
import sys
import zipfile
from pathlib import Path

from .. import db, waive
from ..campaign import campaign_dir
from ..config import Config
from . import netlist_dir
from .report import blocks

OTHER_ROWS = 12     # free rows on the sheet "Other hardware"
OTHER_PART = "other"

ROLE_FTTI = "within the FTTI"
ROLE_LATENT = "only for latent faults"
ROLE_NONE = "not at all"

# Metric, unit, and the targets for ASIL B, C and D: ISO 26262-5:2018, tables
# 4 to 6, as the sources in doc/fmeda.md give them.
TARGETS = {"spfm": (0.90, 0.97, 0.99), "lfm": (0.60, 0.80, 0.90), "pmhf": (100, 100, 10)}

_MECHANISMS = [("signature", db.DETECTED_SIGNATURE), ("trap", db.DETECTED_TRAP),
               ("hang", db.DETECTED_HANG), ("abnormal", db.ABNORMAL_END)]


# --- the measured rows ---------------------------------------------------------

def _measure(cfg: Config, con) -> list[dict]:
    """The rows of the gate report, each with the part it belongs to."""
    rows = []
    for r in blocks(cfg, con):
        part = next((p.name for p in cfg.gate_parts
                     if any(f"{r['instance']}.".startswith(x) for x in p.prefixes)), OTHER_PART)
        out = r["outcomes"]
        row = {"part": part, **{k: r[k] for k in ("instance", "module", "cells", "flops",
                                                  "faults", "waived")}}
        row.update((name, out[o]) for name, o in _MECHANISMS)
        row["not_detected"] = out[db.UNDETECTED_OBSERVED] + out[db.UNDETECTED_SILENT]
        row["no_result"] = r["faults"] - row["not_detected"] - r["detected"]
        row["monitor_detected"] = r["monitor_detected"]
        rows.append(row)
    return rows


_COUNTS = ["cells", "flops", "faults", "waived", "signature", "trap", "hang", "abnormal",
           "not_detected", "no_result", "monitor_detected"]


def _by_part(cfg: Config, rows: list[dict]) -> list[dict]:
    """The same added up by part, in the order of the configuration."""
    function = {p.name: p.function for p in cfg.gate_parts}
    parts = [p for p in [*function, OTHER_PART] if any(r["part"] == p for r in rows)]
    out = []
    for name in parts:
        mine = [r for r in rows if r["part"] == name]
        out.append({"part": name, "function": function.get(name, "in no part of stl.toml"),
                    **{k: sum(r[k] for r in mine) for k in _COUNTS}})
    return out


def _write_csv(path: Path, parts: list[dict]) -> None:
    cells = sum(p["cells"] for p in parts)
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["part", *_COUNTS, "cells_pct", "waived_pct", "detected", "coverage_pct",
                    "coverage_without_waived_pct"])
        for p in parts:
            hit = sum(p[name] for name, _ in _MECHANISMS)
            kept = p["faults"] - p["waived"]
            w.writerow([p["part"], *(p[k] for k in _COUNTS), f"{100 * p['cells'] / cells:.2f}",
                        f"{100 * p['waived'] / p['faults']:.2f}" if p["faults"] else "", hit,
                        f"{100 * hit / p['faults']:.2f}" if p["faults"] else "",
                        f"{100 * hit / kept:.2f}" if kept else ""])


# --- where the numbers come from -----------------------------------------------

def _fixed_time() -> datetime.datetime | None:
    """The time to write into the workbook if it has to come out the same every
    time, as in a release: https://reproducible-builds.org/specs/source-date-epoch
    """
    epoch = os.environ.get("SOURCE_DATE_EPOCH")
    return datetime.datetime.fromtimestamp(int(epoch), datetime.UTC) if epoch else None


def _git(path: Path) -> str:
    """The commit of a checkout, and whether it has changes."""
    def git(*args: str) -> str:
        return subprocess.run(["git", "-C", str(path), *args], capture_output=True, text=True,
                              check=True).stdout.strip()
    try:
        commit = git("rev-parse", "HEAD")
        changed = git("status", "--porcelain", "--untracked-files=no")
    except (OSError, subprocess.CalledProcessError):
        return "unknown: not a git checkout"
    return commit + (" with changes that are not committed" if changed else "")


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else "file not there"


def _yosys(cfg: Config) -> str:
    log = netlist_dir(cfg) / "yosys.log"
    if log.exists():
        with open(log, errors="replace") as f:
            for line in f:
                if m := re.match(r"\s*(Yosys \d\S*)", line):
                    return m[1]
    return "unknown: no yosys.log next to the netlist"


def _sources(cfg: Config, con, name: str, rows: list[dict]) -> list[tuple[str, object]]:
    sha, cycles = con.execute("SELECT sha256, golden_cycles FROM program").fetchone()
    reasons = ", ".join(f"{n} {r}" for r, n in con.execute(
        "SELECT reason, COUNT(*) FROM waive GROUP BY 1 ORDER BY 1")) or "none"
    return [
        ("Workbook written on", (_fixed_time() or datetime.datetime.now()).date().isoformat()),
        ("ibex-stl commit", _git(cfg.root)),
        ("Ibex commit", _git(cfg.ibex_root)),
        ("", "Both are the checkouts at the time the workbook was written. The campaign does "
             "not record the commits it was run from, nor its date: the hashes below say what "
             "it was run on."),
        ("Program", name),
        ("Program, SHA-256 of the .vmem", sha),
        ("Program, cycles without a fault", cycles),
        ("Core configuration", "Ibex small, as in tb/stl_core.sv"),
        ("Netlist, SHA-256 of golden.sv", _sha256(netlist_dir(cfg) / "golden.sv")),
        ("Netlist, synthesised by", _yosys(cfg)),
        ("Cell library", "none: the generic gates of Yosys, at most three inputs each, mapped "
                         "module by module. There are no areas; a share is a share of cells."),
        ("Fault model", "stuck-at-0 and stuck-at-1 on every pin of every cell, one fault at a "
                        "time, permanent from the end of the start-up code on"),
        ("Faults", sum(r["faults"] for r in rows)),
        ("Faults without a result", sum(r["no_result"] for r in rows)),
        ("Faults waived as without effect", reasons),
        ("Waive list, SHA-256 of waive.csv", _sha256(cfg.faults_dir / "waive.csv")),
    ]


_NOT_COVERED = [
    "Transient faults. None was injected, and a test that runs now and then does not find a "
    "fault that is gone by then. The library's coverage of them is taken as 0.",
    "Bridging, open, transition and delay faults, and more than one fault at a time.",
    "The netlist of the product. Number and kind of the cells come from Yosys's synthesis; the "
    "shares, and to a lesser degree the coverage, are approximations for any other netlist.",
    "Anything that is not a cell: wires, the clock tree, power, package and pins.",
    "Everything outside the core: memories, bus, watchdog, interrupt controller.",
    "Logic that only a slow bus exercises: the testbench's bus never makes the core wait.",
    "Debug mode. The debug request is tied off, and much of the debug logic is waived on it.",
    "How faults are spread within a part. A part's failure rate is taken to be spread evenly "
    "over its pin faults.",
    "The time between two runs of the library, and the time the system takes to react.",
]

# Title, link, and what was taken from it.
_REFERENCES = [
    ("ISO 26262-5:2018, clauses 8 and 9, annexes C and E; ISO 26262-11:2018, clause 5.1",
     "The standard itself. It was not at hand when this was written; check against it.", ""),
    ("D. Johansson, P. Karlsson: Safety mechanisms for random ECU hardware failures in "
     "compliance with ISO 26262, Chalmers University of Technology, 2015, section 2.6",
     "The fault classes and the formulas of SPFM, LFM and PMHF, after the edition of 2011.",
     "https://publications.lib.chalmers.se/records/fulltext/218280/218280.pdf"),
    ("Texas Instruments, SLOA294A: Understanding Functional Safety FIT Base Failure Rate "
     "Estimates per IEC 62380 and SN 29500, table 2-1",
     "The targets by ASIL.", "https://www.ti.com/lit/SLOA294"),
    ("iso26262.academy: SPFM, LFM and PMHF Calculator",
     "The same formulas and targets with the equation and table numbers of the edition of 2018, "
     "and which targets are recommended and which required.",
     "https://iso26262.academy/features/hardware-metrics-calculator"),
    ("Siemens EDA: Similar but different - The tale of transient and permanent faults",
     "Separate analysis of transient faults, no LFM for them, and little or no coverage of "
     "them by a software test library.",
     "https://static.sw.cdn.siemens.com/siemens-disw-assets/public/1cJxQvFPDlqp9ZGrEoY3xG/en-US/"
     "siemens-eda-wp_similar-but-different-the-tale-of-transient-and-permanent-faults.pdf"),
]


# --- the workbook --------------------------------------------------------------

class _Book:
    """The workbook and its few styles."""

    def __init__(self):
        try:
            import openpyxl
        except ImportError:
            raise RuntimeError("the workbook needs the Python package openpyxl "
                               "(pip install openpyxl); the CSV file was written") from None
        from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
        self.wb = openpyxl.Workbook()
        self.wb.remove(self.wb.active)
        fill = lambda rgb: PatternFill("solid", start_color=rgb, end_color=rgb)  # noqa: E731
        self.fills = {"input": fill("FFF2CC"), "measured": fill("DDEBF7"), "target": fill("E4DFEC"),
                      "head": fill("404040"), "total": fill("EDEDED")}
        thin = Side(style="thin", color="BFBFBF")
        self.border = Border(left=thin, right=thin, top=thin, bottom=thin)
        self.fonts = {None: Font(name="Arial", size=10),
                      "bold": Font(name="Arial", size=10, bold=True),
                      "input": Font(name="Arial", size=10, color="0000FF"),
                      "head": Font(name="Arial", size=10, bold=True, color="FFFFFF"),
                      "title": Font(name="Arial", size=14, bold=True)}
        self.align = lambda h, wrap: Alignment(horizontal=h, vertical="top" if wrap else "center",
                                               wrap_text=wrap)

    def sheet(self, title: str, widths: list[float], landscape: bool = True):
        from openpyxl.utils import get_column_letter
        ws = self.wb.create_sheet(title)
        for i, w in enumerate(widths, 1):
            ws.column_dimensions[get_column_letter(i)].width = w
        ws.sheet_view.showGridLines = False
        ws.page_setup.orientation = "landscape" if landscape else "portrait"
        ws.page_setup.paperSize = ws.PAPERSIZE_A4
        ws.page_setup.fitToWidth, ws.page_setup.fitToHeight = 1, 0
        ws.sheet_properties.pageSetUpPr.fitToPage = True
        return ws

    def put(self, ws, ref: str, value, kind: str | None = None, fmt: str | None = None,
            wrap: bool = False, bold: bool = False):
        """Write one cell. `kind`: input, measured, target, calc, head, total;
        None for plain text."""
        c = ws[ref]
        c.value = value
        c.font = self.fonts["input" if kind == "input" else "head" if kind == "head"
                            else "bold" if bold or kind == "total" else None]
        if kind in self.fills:
            c.fill = self.fills[kind]
        if kind:
            c.border = self.border
        if fmt:
            c.number_format = fmt
        c.alignment = self.align("center" if kind == "head" else None, wrap or kind == "head")
        return c

    def title(self, ws, text: str, below: str = ""):
        ws["A1"].value, ws["A1"].font = text, self.fonts["title"]
        if below:
            self.put(ws, "A2", below)

    def name(self, name: str, ws, ref: str):
        from openpyxl.workbook.defined_name import DefinedName
        col, row = re.match(r"([A-Z]+)(\d+)$", ref).groups()
        self.wb.defined_names[name] = DefinedName(name, attr_text=f"'{ws.title}'!${col}${row}")

    def choice(self, ws, ref: str, values: list[str]):
        from openpyxl.worksheet.datavalidation import DataValidation
        dv = DataValidation(type="list", formula1='"' + ",".join(values) + '"', allow_blank=True,
                            showErrorMessage=True, error="One of: " + ", ".join(values))
        ws.add_data_validation(dv)
        dv.add(ref)

    def number(self, ws, ref: str, most: float | None = None):
        from openpyxl.worksheet.datavalidation import DataValidation
        dv = DataValidation(type="decimal", operator="between" if most is not None
                            else "greaterThanOrEqual", formula1="0",
                            formula2=None if most is None else str(most), allow_blank=True,
                            showErrorMessage=True,
                            error="A number, 0 or more" if most is None
                            else "A number from 0 % to 100 %")
        ws.add_data_validation(dv)
        dv.add(ref)

    def colour(self, ws, ref: str, text: str, rgb: str):
        """Colour the cells of `ref` whose text begins with `text`."""
        from openpyxl.formatting.rule import FormulaRule
        from openpyxl.styles import PatternFill
        first = ref.split(":")[0]
        ws.conditional_formatting.add(ref, FormulaRule(
            formula=[f'LEFT({first},{len(text)})="{text}"'],
            fill=PatternFill("solid", start_color=rgb, end_color=rgb, bgColor=rgb)))


FIT, PCT, INT = "#,##0.0000", "0.00%", "#,##0"
_GREEN, _RED, _AMBER = "C6E0B4", "F4B084", "FFD966"

# Key, label, unit, what it means; then the value that stands in the cell when
# the workbook is written (None: the integrator has to fill it in), and what
# may be entered: a number, a share, or one of a list.
_YESNO = ["yes", "no"]
_INPUTS = [
    ("Failure rate of the core, permanent faults (fill in one of the first two)", [
        ("rate_total", "Total failure rate of the core", "FIT",
         "Die failure rate of the core's logic for permanent faults, for your process and "
         "mission profile. 1 FIT is one failure in 10^9 hours.", None, "number"),
        ("rate_gate", "or: failure rate per gate", "FIT", "Used when there is no total.", None,
         "number"),
        ("gates", "   number of gates", "", "With a rate per gate. Empty: the cells of the "
         "netlist of this campaign.", None, "optional"),
    ]),
    ("How the library is used", [
        ("role", "The library runs", "", f"'{ROLE_FTTI}': every test is run again, and the system "
         f"has reacted, within the fault-tolerant time interval of the safety goal. "
         f"'{ROLE_LATENT}': at start-up for example, and within the interval for multiple-point "
         "faults; it then adds nothing to SPFM.", None, [ROLE_FTTI, ROLE_LATENT, ROLE_NONE]),
        ("watchdog", "A watchdog outside the core", "", "The system takes anything but a correct "
         "pass in time for a failure. Without it, faults that ended in 'hang' or 'abnormal' "
         "count as not detected.", None, _YESNO),
        ("trap", "A trap handler that reports", "", "A trap the tests did not raise on purpose is "
         "reported as a failure. Without it, faults that ended in 'trap' count as not detected. "
         "Many of these traps are bus errors, which depend on the memory map.", None, _YESNO),
        ("waive", "Faults without effect are safe", "", "The waived faults are safe faults if the "
         "system keeps to doc/assumptions.md: debug is off, and the inputs tied in "
         "tb/stl_core.sv do not change. 'no': they count as dangerous and not detected.", None,
         _YESNO),
    ]),
    ("For every part, unless the sheet Parts says otherwise", [
        ("related", "Share that is safety related", "", "The rest is left out of the metrics. "
         "100 % leaves nothing out; that is the careful side for PMHF, not always for SPFM.", 1,
         "share"),
        ("safe", "Safe fraction", "", "Of the safety-related faults that have an effect on the "
         "core, the share that cannot violate the safety goal in your application.", 0, "share"),
        ("other", "Coverage of other mechanisms", "", "Of the dangerous faults the library leaves "
         "(all of them, if it does not run within the FTTI), the share another mechanism, such as "
         "lockstep, controls in time.", 0, "share"),
        ("reported", "Share of those that is reported", "", "Of the faults the other mechanism "
         "controls, the share that is also reported or noticed, and so does not stay latent.", 0,
         "share"),
    ]),
    ("Transient faults of the core (the library covers none of them)", [
        ("t_rate", "Failure rate, transient faults", "FIT", "Soft errors of the core's flops and "
         "logic. Empty: transient faults are not in any figure, and the metrics say so.", None,
         "optional"),
        ("t_related", "Share that is safety related", "", "", 1, "share"),
        ("t_safe", "Safe fraction", "", "", 0, "share"),
        ("t_other", "Coverage of other mechanisms", "", "Such as lockstep or parity.", 0, "share"),
    ]),
    ("For the latent-fault metric", [
        ("lfm", "All mechanisms are listed", "", "The sheet Other hardware has the hardware of "
         "every safety mechanism (watchdog, monitor, lockstep core, ...). A mechanism's own "
         "faults are a large part of the latent ones, so without them there is no LFM.", "no",
         _YESNO),
    ]),
]


def _inputs(b: _Book):
    ws = b.sheet("Inputs", [40, 24, 7, 48, 30, 90])
    b.title(ws, "Inputs", "Yellow cells are yours. Say in column D where each value comes from; "
                          "a value without a reason is shown as not confirmed.")
    for col, text in zip("ABCDEF", ["Input", "Value", "Unit", "Source or reason", "State",
                                    "Meaning"]):
        b.put(ws, f"{col}4", text, "head")
    row, states = 5, []
    for group, items in _INPUTS:
        b.put(ws, f"A{row}", group, bold=True)
        row += 1
        for key, label, unit, text, value, kind in items:
            v, why = f"B{row}", f"D{row}"
            b.put(ws, f"A{row}", label, "calc", wrap=True)
            b.put(ws, v, value, "input", PCT if kind == "share" else "General")
            b.put(ws, f"C{row}", unit, "calc")
            b.put(ws, why, None, "input", wrap=True)
            b.put(ws, f"F{row}", text, "calc", wrap=True)
            b.name(f"in_{key}", ws, v)
            if isinstance(kind, list):
                given = "OR(" + ",".join(f'{v}="{x}"' for x in kind) + ")"
            else:
                given = f"AND(ISNUMBER({v}),{v}>=0" + (f",{v}<=1)" if kind == "share" else ")")
            unsure = "not confirmed" if value is None else "placeholder, not confirmed"
            state = f'IF(NOT({given}),"MISSING",IF({why}="","{unsure}","ok"))'
            if key == "rate_total":
                state = (f'IF(in_rate_gate="",{state},IF({v}="","not used",'
                         '"MISSING: give one, not both"))')
            elif kind in ("number", "optional"):
                state = f'IF({v}="","not used",{state})'
            b.put(ws, f"E{row}", f"={state}", "calc")
            if isinstance(kind, list):
                b.choice(ws, v, kind)
            else:
                b.number(ws, v, 1 if kind == "share" else None)
            ws.row_dimensions[row].height = 13.5 * max(1, -(-len(text) // 88), -(-len(label) // 38))
            states.append(f"E{row}")
            row += 1
        row += 1
    area = f"E5:E{row - 1}"
    for text, rgb in (("MISSING", _RED), ("not confirmed", _AMBER), ("placeholder", _AMBER),
                      ("ok", _GREEN)):
        b.colour(ws, area, text, rgb)
    b.put(ws, f"A{row}", "From these", bold=True)
    total = row + 1
    b.put(ws, f"A{total}", "Failure rate used, permanent faults", "calc")
    b.put(ws, f"B{total}", "=IF(COUNT(in_rate_total,in_rate_gate)<>1,0,IF(COUNT(in_rate_total)=1,"
                           "in_rate_total,in_rate_gate*IF(COUNT(in_gates)=1,in_gates,n_cells)))",
          "calc", FIT)
    b.put(ws, f"C{total}", "FIT", "calc")
    b.name("rate_used", ws, f"B{total}")
    b.put(ws, f"A{total + 1}", "Inputs missing", "calc")
    b.put(ws, f"B{total + 1}", f'=COUNTIF({area},"MISSING*")', "calc", INT)
    b.name("n_missing", ws, f"B{total + 1}")
    b.put(ws, f"A{total + 2}", "Inputs not confirmed", "calc")
    b.put(ws, f"B{total + 2}", f'=COUNTIF({area},"not confirmed")'
                               f'+COUNTIF({area},"placeholder, not confirmed")', "calc", INT)
    b.name("n_unconfirmed", ws, f"B{total + 2}")
    ws.freeze_panes = "B5"
    return ws


def _instances(b: _Book, rows: list[dict]):
    cols = [("Part", "part", 22), ("Instance", "instance", 78), ("Module", "module", 24),
            ("Cells", "cells", 9), ("of them flops", "flops", 9), ("Faults", "faults", 9),
            ("Without effect (waived)", "waived", 11), ("Detected: signature", "signature", 11),
            ("Detected: trap", "trap", 10), ("Detected: hang", "hang", 10),
            ("Detected: abnormal end", "abnormal", 10), ("Not detected", "not_detected", 10),
            ("No result", "no_result", 9)]
    ws = b.sheet("Instances", [c[2] for c in cols] + [11, 11])
    b.title(ws, "Instances of the netlist, as measured",
            "One row per instance, as in the gate report. The sheet Parts adds them up by "
            "column A; to cut the parts in another way, change the names there.")
    letters = dict(zip([c[1] for c in cols], "ABCDEFGHIJKLM"))
    for (text, key, _), col in zip(cols, "ABCDEFGHIJKLM"):
        b.put(ws, f"{col}4", text, "head")
    b.put(ws, "N4", "Coverage, all faults", "head")
    b.put(ws, "O4", "Coverage, without waived", "head")
    ws.row_dimensions[4].height = 42
    for i, r in enumerate(rows, 5):
        for key, col in letters.items():
            b.put(ws, f"{col}{i}", r[key], "input" if key == "part" else "measured",
                  INT if key in _COUNTS else None)
    last, total = 4 + len(rows), 5 + len(rows)
    b.put(ws, f"A{total}", "Total", "total")
    for col in "BC":
        b.put(ws, f"{col}{total}", None, "total")
    for key, col in letters.items():
        if key in _COUNTS:
            b.put(ws, f"{col}{total}", f"=SUM({col}5:{col}{last})", "total", INT)
    for i in range(5, total + 1):
        kind = "total" if i == total else "calc"
        b.put(ws, f"N{i}", f"=IF(F{i}=0,0,SUM(H{i}:K{i})/F{i})", kind, PCT)
        b.put(ws, f"O{i}", f"=IF(F{i}-G{i}=0,0,SUM(H{i}:K{i})/(F{i}-G{i}))", kind, PCT)
    ws.freeze_panes = "D5"
    ws.auto_filter.ref = f"A4:O{last}"
    b.name("n_cells", ws, f"D{total}")
    b.name("n_faults", ws, f"F{total}")
    return {k: f"Instances!${c}$5:${c}${last}" for k, c in letters.items()}, \
           {k: f"Instances!${c}${total}" for k, c in letters.items()}


# The columns of the sheet Parts: key, heading, kind, format, width, formula.
# {key} in a formula is the cell of that column in the same row.
def _default(key: str) -> str:
    return f'IF({{own_{key}}}="",in_{key},{{own_{key}}})'


_PARTS = [
    ("part", "Part", "text", None, 22, None),
    ("function", "What it does", "text", None, 40, None),
    ("effect", "Failure modes and their effect on the safety goal; reasons for the inputs of "
               "this row", "input", None, 44, None),
    ("cells", "Cells", "measured", INT, 9, "SUM"),
    ("flops", "of them flops", "measured", INT, 9, "SUM"),
    ("faults", "Faults", "measured", INT, 9, "SUM"),
    ("waived", "Without effect (waived)", "measured", INT, 10, "SUM"),
    ("signature", "Detected: signature", "measured", INT, 10, "SUM"),
    ("trap", "Detected: trap", "measured", INT, 10, "SUM"),
    ("hang", "Detected: hang", "measured", INT, 10, "SUM"),
    ("abnormal", "Detected: abnormal end", "measured", INT, 10, "SUM"),
    ("own_size", "Area or gates in your netlist (all rows or none)", "input", "General", 13, None),
    ("own_related", "Share that is safety related", "input", PCT, 10, None),
    ("own_safe", "Safe fraction", "input", PCT, 10, None),
    ("own_other", "Coverage of other mechanisms", "input", PCT, 11, None),
    ("own_reported", "Share of those that is reported", "input", PCT, 11, None),
    ("share", "Share of the core", "calc", PCT, 10,
     "=IF(own_sizes,{own_size}/{own_size_sum},{cells}/{cells_sum})"),
    ("coverage", "Coverage of the library", "calc", PCT, 10,
     '=IF({faults}-IF(in_waive="yes",{waived},0)<=0,0,({signature}+IF(in_trap="yes",{trap},0)'
     '+IF(in_watchdog="yes",{hang}+{abnormal},0))/({faults}-IF(in_waive="yes",{waived},0)))'),
    ("rate", "λ", "calc", FIT, 11, "=rate_used*{share}"),
    ("sr", "λ safety related", "calc", FIT, 11, "={rate}*" + _default("related")),
    ("s", "λ safe", "calc", FIT, 11,
     '={sr}*(1-(1-IF(AND(in_waive="yes",{faults}>0),{waived}/MAX({faults},1),0))*(1-'
     + _default("safe") + "))"),
    ("left", "Share of the dangerous faults no mechanism controls", "calc", PCT, 12,
     f'=(1-IF(in_role="{ROLE_FTTI}",{{coverage}},0))*(1-' + _default("other") + ")"),
    ("spf", "λ single-point", "calc", FIT, 11, "=IF({left}=1,{sr}-{s},0)"),
    ("rf", "λ residual", "calc", FIT, 11, "=IF({left}=1,0,({sr}-{s})*{left})"),
    ("mpf", "λ multiple-point", "calc", FIT, 11, "={sr}-{s}-{spf}-{rf}"),
    ("latent", "of it latent", "calc", FIT, 11,
     f'=({{sr}}-{{s}})*(1-IF(in_role="{ROLE_FTTI}",{{coverage}},0))*' + _default("other")
     + "*(1-" + _default("reported") + f')*(1-IF(in_role="{ROLE_LATENT}",{{coverage}},0))'),
    ("part_of_left", "Share of all single-point and residual", "calc", PCT, 11,
     "=IF({spf_sum}+{rf_sum}=0,0,({spf}+{rf})/({spf_sum}+{rf_sum}))"),
]
_SUMMED = ["cells", "flops", "faults", "waived", "signature", "trap", "hang", "abnormal",
           "own_size", "share", "rate", "sr", "s", "spf", "rf", "mpf", "latent", "part_of_left"]


def _parts(b: _Book, parts: list[dict], source: dict[str, str]):
    from openpyxl.utils import get_column_letter
    ws = b.sheet("Parts", [c[4] for c in _PARTS])
    b.title(ws, "Parts of the core, permanent faults",
            "Blue: measured in the campaign. Yellow: yours; an empty share takes the value of the "
            "sheet Inputs. White: calculated. λ in FIT.")
    col = {c[0]: get_column_letter(i) for i, c in enumerate(_PARTS, 1)}
    first, last = 5, 4 + len(parts)
    total = last + 1
    for key, text, *_ in _PARTS:
        b.put(ws, f"{col[key]}4", text, "head")
    ws.row_dimensions[4].height = 82
    for i, p in enumerate(parts, first):
        refs = {k: f"{c}{i}" for k, c in col.items()}
        refs |= {f"{k}_sum": f"{c}${total}" for k, c in col.items()}
        for key, _, kind, fmt, _, formula in _PARTS:
            if formula == "SUM":
                value = f"=SUMIF({source['part']},$A{i},{source[key]})"
            elif formula:
                value = formula.format_map(refs)
            else:
                value = p.get(key)
            b.put(ws, refs[key], value, "calc" if kind == "text" else kind, fmt,
                  wrap=key in ("function", "effect"))
        ws.row_dimensions[i].height = 27
    for key, _, kind, fmt, *_ in _PARTS:
        c = col[key]
        b.put(ws, f"{c}{total}", f"=SUM({c}{first}:{c}{last})" if key in _SUMMED else None,
              "total", fmt)
    b.put(ws, f"A{total}", "Total", "total")
    refs = {k: f"{c}{total}" for k, c in col.items()}
    b.put(ws, refs["coverage"], dict((c[0], c[5]) for c in _PARTS)["coverage"].format_map(refs),
          "total", PCT)
    for key in ("own_related", "own_safe", "own_other", "own_reported"):
        b.number(ws, f"{col[key]}{first}:{col[key]}{last}", 1)
    b.number(ws, f"{col['own_size']}{first}:{col['own_size']}{last}")

    # Transient faults: the same columns, with nothing from the library.
    t = total + 3
    b.put(ws, f"A{t - 1}", "Transient faults of the core, kept apart. None was injected: the "
                           "library's coverage of them is 0.", bold=True)
    c = {k: f"{v}{t}" for k, v in col.items()}
    for key, _, kind, fmt, *_ in _PARTS:
        b.put(ws, c[key], None, "calc", fmt)
    b.put(ws, c["part"], "transient faults", "calc")
    b.put(ws, c["function"], "flops, latches and logic of all parts; inputs on the sheet Inputs",
          "calc", wrap=True)
    b.put(ws, c["coverage"], 0, "calc", PCT)
    b.put(ws, c["rate"], "=IF(COUNT(in_t_rate)=1,in_t_rate,0)", "calc", FIT)
    b.put(ws, c["sr"], f"={c['rate']}*in_t_related", "calc", FIT)
    b.put(ws, c["s"], f"={c['sr']}*in_t_safe", "calc", FIT)
    b.put(ws, c["left"], f"=(1-{c['coverage']})*(1-in_t_other)", "calc", PCT)
    b.put(ws, c["spf"], f"=IF({c['left']}=1,{c['sr']}-{c['s']},0)", "calc", FIT)
    b.put(ws, c["rf"], f"=IF({c['left']}=1,0,({c['sr']}-{c['s']})*{c['left']})", "calc", FIT)
    b.put(ws, c["mpf"], f"={c['sr']}-{c['s']}-{c['spf']}-{c['rf']}", "calc", FIT)
    b.put(ws, c["latent"], "n/a", "calc")
    ws.row_dimensions[t].height = 27
    ws.freeze_panes = "B5"
    ws.print_title_cols = "A:A"

    b.name("n_own_sizes", ws, f"A{t + 3}")
    b.put(ws, f"A{t + 2}", "Rows with an area or gates of your own", "calc")
    b.put(ws, f"A{t + 3}", f"=COUNT({col['own_size']}{first}:{col['own_size']}{last})", "calc", INT)
    b.put(ws, f"A{t + 4}", "Taken for the shares", "calc")
    b.put(ws, f"A{t + 5}", f"=AND(n_own_sizes={len(parts)},{refs['own_size']}>0)", "calc")
    b.name("own_sizes", ws, f"A{t + 5}")
    at = lambda key: f"Parts!${col[key]}${total}"  # noqa: E731
    area = lambda key: f"Parts!${col[key]}${first}:${col[key]}${last}"  # noqa: E731
    return at, area, lambda key: f"Parts!${col[key]}${t}", len(parts)


def _other(b: _Book):
    cols = [("Hardware", 34, "input", None), ("Source or reason", 44, "input", None),
            ("Failure rate, permanent faults (FIT)", 13, "input", "General"),
            ("Share that is safety related", 11, "input", PCT), ("Safe fraction", 10, "input", PCT),
            ("Dangerous faults that cannot violate the goal alone, or are controlled", 17, "input",
             PCT),
            ("Share of those found or noticed before they are latent", 15, "input", PCT),
            ("State", 13, "calc", None), ("λ safety related", 11, "calc", FIT),
            ("λ safe", 11, "calc", FIT), ("λ single-point and residual", 12, "calc", FIT),
            ("λ multiple-point", 11, "calc", FIT), ("of it latent", 11, "calc", FIT)]
    ws = b.sheet("Other hardware", [c[1] for c in cols])
    b.title(ws, "Other hardware of the safety goal",
            "First the safety mechanisms: watchdog, monitor, a second core. A fault of a mechanism "
            "does no harm on its own, so its column F is 100 %. Then any other element. "
            "Empty rows do not count.")
    for (text, *_), c in zip(cols, "ABCDEFGHIJKLM"):
        b.put(ws, f"{c}4", text, "head")
    ws.row_dimensions[4].height = 82
    last = 4 + OTHER_ROWS
    for i in range(5, last + 1):
        formulas = {
            "H": f'=IF(COUNTA(A{i},C{i}:G{i})=0,"",IF(AND(COUNT(C{i}:G{i})=5,MIN(C{i}:G{i})>=0,'
                 f'MAX(D{i}:G{i})<=1),"ok","MISSING"))',
            "I": f'=IF(H{i}="ok",C{i}*D{i},0)', "J": f'=IF(H{i}="ok",I{i}*E{i},0)',
            "K": f'=IF(H{i}="ok",(I{i}-J{i})*(1-F{i}),0)', "L": f"=I{i}-J{i}-K{i}",
            "M": f'=IF(H{i}="ok",L{i}*(1-G{i}),0)'}
        for (_, _, kind, fmt), c in zip(cols, "ABCDEFGHIJKLM"):
            b.put(ws, f"{c}{i}", formulas.get(c), kind, fmt)
    for c in "ABCDEFGHIJKLM":
        b.put(ws, f"{c}{last + 1}", f"=SUM({c}5:{c}{last})" if c in "CIJKLM" else None,
              "total", FIT)
    b.put(ws, f"A{last + 1}", "Total", "total")
    b.number(ws, f"C5:C{last}")
    b.number(ws, f"D5:G{last}", 1)
    b.colour(ws, f"H5:H{last}", "MISSING", _RED)
    ws.freeze_panes = "B5"
    at = dict(zip(["sr", "s", "left", "mpf", "latent"],
                  (f"'Other hardware'!${c}${last + 1}" for c in "IJKLM")))
    return at, f"'Other hardware'!$H$5:$H${last}"


def _metrics(b: _Book, ws, parts, other, instances: dict[str, str], totals: dict) -> None:
    at, area, transient, n_parts = parts
    o, o_state = other
    b.title(ws, "Metrics", "A template to support an analysis, not a certified FMEDA. "
                           "Nothing here replaces the standard or the judgement of who signs.")

    b.put(ws, "A4", "State of the workbook", "head")
    b.put(ws, "B4", '=IF(n_missing>0,"INPUTS MISSING: "&n_missing,IF(NOT(checks_ok),"CHECK FAILED, '
                    'see below",IF(n_unconfirmed>0,"preliminary: "&n_unconfirmed&" inputs not '
                    'confirmed","all inputs given")))', "calc", bold=True)
    for text, rgb in (("INPUTS", _RED), ("CHECK", _RED), ("prel", _AMBER), ("all", _GREEN)):
        b.colour(ws, "B4", text, rgb)

    for c, text in zip("ABCDEFGH", ["Metric", "Value", "Target ASIL B", "Target ASIL C",
                                    "Target ASIL D", "ASIL B", "ASIL C", "ASIL D"]):
        b.put(ws, f"{c}6", text, "head")
    b.put(ws, "I6", "What it covers", "head")
    ws.row_dimensions[6].height = 28
    ready = "AND(n_missing=0,checks_ok)"
    core_left = f"({at('spf')}+{at('rf')})"
    t_left = f"({transient('spf')}+{transient('rf')})"
    all_left = f"({core_left}+{t_left}+{o['left']})"
    all_sr = f"({at('sr')}+{transient('sr')}+{o['sr']})"
    perm_rest = f"({at('sr')}+{o['sr']}-{core_left}-{o['left']})"

    def metric(left: str, whole: str) -> str:
        return f'IF({whole}<=0,"nothing to count",1-{left}/{whole})'
    has_t = "COUNT(in_t_rate)=1"
    rows = [
        ("SPFM, core, permanent faults", f'=IF(NOT({ready}),"-",{metric(core_left, at("sr"))})',
         "spfm", '="The core alone. "&IF(in_role="' + ROLE_FTTI + '","The library counts, because '
         'it is stated to run within the FTTI.","The library adds nothing: it is not stated to run '
         'within the FTTI.")'),
        ("SPFM, core, transient faults",
         f'=IF(NOT({ready}),"-",IF(NOT({has_t}),"no rate given",'
         f'{metric(t_left, transient("sr"))}))',
         "spfm", "The core alone. The library covers none of these."),
        ("SPFM, everything entered", f'=IF(NOT({ready}),"-",{metric(all_left, all_sr)})', "spfm",
         f'="Core and Other hardware, "&IF({has_t},"transient faults of the core included.",'
         '"WITHOUT transient faults: no rate given.")'),
        ("LFM, everything entered, permanent faults",
         f'=IF(NOT({ready}),"-",IF(OR(in_lfm<>"yes",COUNTIF({o_state},"ok")=0),"not evaluated",'
         + metric(f"({at('latent')}+{o['latent']})", perm_rest) + "))", "lfm",
         "Only evaluated when the sheet Other hardware lists the safety mechanisms and Inputs says "
         "it lists them all. Does not apply to transient faults."),
        ("Contribution to PMHF, FIT", f'=IF(NOT({ready}),"-",{all_left})', "pmhf",
         "Single-point and residual faults of everything entered. Two faults that meet are not in "
         "it, so PMHF is higher. The target is for the whole item, not for the core."),
    ]
    for i, (text, formula, kind, scope) in enumerate(rows, 7):
        b.put(ws, f"A{i}", text, "calc", bold=True)
        b.put(ws, f"B{i}", formula, "calc", FIT if kind == "pmhf" else PCT, bold=True)
        for c, v, target in zip("FGH", "CDE", TARGETS[kind]):
            b.put(ws, f"{v}{i}", target, "target", '"< "#,##0' if kind == "pmhf" else '"≥ "0%')
            verdict = (f'IF($B{i}<{v}{i},"not exceeded","EXCEEDED")' if kind == "pmhf"
                       else f'IF($B{i}>={v}{i},"met","NOT MET")')
            b.put(ws, f"{c}{i}", f'=IF(ISNUMBER($B{i}),{verdict},"-")', "calc")
        b.put(ws, f"I{i}", scope, "calc", wrap=True)
        ws.row_dimensions[i].height = 41
    for text, rgb in (("met", _GREEN), ("NOT MET", _RED), ("EXCEEDED", _RED)):
        b.colour(ws, "F7:H11", text, rgb)
    b.put(ws, "A13", "The standard gives no targets for ASIL A, and only recommends those for ASIL "
                     "B and the LFM for ASIL C. The target cells can be changed.")

    b.put(ws, "A15", "Failure rates, FIT", "head")
    for c, text in zip("BCDE", ["Core, permanent", "Core, transient", "Other hardware", "Sum"]):
        b.put(ws, f"{c}15", text, "head")
    lines = [("λ safety related", at("sr"), transient("sr"), o["sr"]),
             ("λ safe", at("s"), transient("s"), o["s"]),
             ("λ single-point and residual", core_left, t_left, o["left"]),
             ("λ multiple-point", at("mpf"), transient("mpf"), o["mpf"]),
             ("   of it latent", at("latent"), None, o["latent"])]
    for i, (text, *cells) in enumerate(lines, 16):
        b.put(ws, f"A{i}", text, "calc")
        for c, ref in zip("BCD", cells):
            b.put(ws, f"{c}{i}", f"={ref}" if ref else "n/a", "calc", FIT)
        b.put(ws, f"E{i}", f"=SUM(B{i}:D{i})", "calc", FIT)

    b.put(ws, "A22", "Coverage of the library, permanent faults", "head")
    b.put(ws, "B22", "Value", "head")
    hit = "+".join(instances[k] for k in ("signature", "trap", "hang", "abnormal"))
    for i, (text, formula) in enumerate([
            ("Measured, of all faults", f"=({hit})/n_faults"),
            ("Measured, without the waived ones", f"=({hit})/(n_faults-{instances['waived']})"),
            ("With the answers on Inputs, parts weighted by share",
             f"=SUMPRODUCT({area('share')},{area('coverage')})")], 23):
        b.put(ws, f"A{i}", text, "calc", wrap=True)
        b.put(ws, f"B{i}", formula, "calc", PCT)
    ws.row_dimensions[25].height = 27

    b.put(ws, "A27", "Checks", "head")
    b.put(ws, "B27", "Result", "head")
    shares = [area(f"own_{k}") for k in ("related", "safe", "other", "reported")]
    entries = f"Parts!{shares[0].split('!')[1].split(':')[0]}:{shares[-1].split(':')[1]}"
    checks = [
        ("Every instance is in a part: cells", f"{at('cells')}={instances['cells']}"),
        ("Every instance is in a part: faults", f"{at('faults')}={instances['faults']}"),
        ("Cells, faults and detected faults are those of the campaign",
         f"AND({instances['cells']}={totals['cells']},{instances['faults']}={totals['faults']},"
         f"{hit}={totals['detected']})"),
        ("Every fault of the campaign has a result", f"{instances['no_result']}=0"),
        ("The shares of the parts add up to 100 %", f"ABS({at('share')}-1)<0.000000001"),
        ("The classes add up to the safety-related rate",
         "ABS(E16-E17-E18-E19)<=0.000000001*MAX(E16,1)"),
        ("Shares entered on Parts are numbers from 0 % to 100 %",
         f'AND(COUNTA({entries})=COUNT({entries}),COUNTIF({entries},"<0")=0,'
         f'COUNTIF({entries},">1")=0)'),
        ("Area or gates of your own: in every row or in none",
         f'AND(OR(n_own_sizes=0,own_sizes),COUNTA({area("own_size")})=n_own_sizes,'
         f'COUNTIF({area("own_size")},"<0")=0)'),
        ("Rows on Other hardware are complete", f'COUNTIF({o_state},"MISSING")=0'),
    ]
    for i, (text, test) in enumerate(checks, 28):
        b.put(ws, f"A{i}", text, "calc", wrap=True)
        b.put(ws, f"B{i}", f'=IF({test},"ok","CHECK")', "calc")
        ws.row_dimensions[i].height = 27
    last = 27 + len(checks)
    b.put(ws, f"A{last + 1}", "All checks", "calc", bold=True)
    b.put(ws, f"B{last + 1}", f'=COUNTIF(B28:B{last},"ok")={len(checks)}', "calc")
    b.name("checks_ok", ws, f"B{last + 1}")
    b.colour(ws, f"B28:B{last}", "CHECK", _RED)
    b.colour(ws, f"B28:B{last}", "ok", _GREEN)


_README = [
    ("What this is", [
        "A template to support an analysis after ISO 26262-5, written by ibex-stl from the results "
        "of a fault campaign. It is not a certified FMEDA, and no statement that a product "
        "reaches an ASIL.",
        "Measured: for each part of the Ibex core, its cells, its stuck-at faults, and how many of "
        "them the self-test library detects. Everything else is yours to state.",
    ]),
    ("How to use it", [
        "1. Fill in the sheet Inputs. Until nothing is missing there, the metrics show '-'.",
        "2. On Parts, overwrite the shares where a part differs from the rest, and describe its "
        "failure modes and their effect on your safety goal. With a netlist of your own, enter "
        "the area or the gates of every part: the shares here come from generic gates.",
        "3. On Other hardware, list the safety mechanisms the system adds, then any other element "
        "of the safety goal.",
        "4. Read Metrics: first the state of the workbook, then the figures.",
    ]),
    ("What to keep in mind", [
        "The coverage of the library counts for SPFM only if all of it runs again, and the system "
        "reacts, within the fault-tolerant time interval. The campaign says nothing about that.",
        "Transient faults are not covered by the library. They have a row of their own on Parts "
        "and a line of their own in Metrics. Without a rate for them, no figure includes them.",
        "SPFM for permanent faults of the core alone does not depend on the failure rate, as long "
        "as the rate is spread by size. PMHF does.",
        "One workbook is for one safety goal.",
    ]),
]


def _readme(b: _Book, ws) -> None:
    b.title(ws, "FMEDA template: Ibex core with the ibex-stl self-test library")
    row = 3
    for head, texts in _README:
        b.put(ws, f"A{row}", head, bold=True)
        for text in texts:
            row += 1
            b.put(ws, f"A{row}", text, wrap=True)
            ws.row_dimensions[row].height = 13.5 * -(-len(text) // 105)
        row += 2
    b.put(ws, f"A{row}", "Colours", bold=True)
    for kind, text in (("input", "Yours to fill in"),
                       ("measured", "Measured in the fault campaign"),
                       ("calc", "Calculated by a formula"),
                       ("target", "Target given by the standard")):
        row += 1
        b.put(ws, f"A{row}", text, kind)


def _sources_sheet(b: _Book, rows: list[tuple[str, object]]) -> None:
    ws = b.sheet("Sources", [38, 110])
    b.title(ws, "Where the numbers come from")
    row = 3
    for label, value in rows:
        b.put(ws, f"A{row}", label, "calc")
        b.put(ws, f"B{row}", value, "measured" if label else "calc", INT if isinstance(value, int)
              else None, wrap=True).alignment = b.align("left", True)
        ws.row_dimensions[row].height = 13.5 * -(-len(str(value)) // 112)
        row += 1
    row += 1
    b.put(ws, f"A{row}", "Not covered", bold=True)
    for text in _NOT_COVERED:
        row += 1
        b.put(ws, f"A{row}", None, "calc")
        b.put(ws, f"B{row}", text, "calc", wrap=True)
        ws.row_dimensions[row].height = 13.5 * -(-len(text) // 112)
    row += 2
    b.put(ws, f"A{row}", "Definitions and targets", bold=True)
    for title, what, link in _REFERENCES:
        row += 1
        b.put(ws, f"A{row}", what, "calc", wrap=True)
        c = b.put(ws, f"B{row}", f"{title}\n{link}" if link else title, "calc", wrap=True)
        if link:
            c.hyperlink = link
        ws.row_dimensions[row].height = 13.5 * max(-(-len(what) // 36), 3)


def _fix_times(path: Path, when: datetime.datetime) -> None:
    """Put `when` in the place of the time of writing, which openpyxl leaves in
    the properties and for every file of the archive."""
    with zipfile.ZipFile(path) as z:
        members = [(name, z.read(name)) for name in z.namelist()]
    stamp = f"{when:%Y-%m-%dT%H:%M:%SZ}".encode()
    with zipfile.ZipFile(path, "w") as z:
        for name, data in members:
            if name == "docProps/core.xml":
                data = re.sub(rb"(<dcterms:(?:created|modified)\b[^>]*>)[^<]*",
                              rb"\g<1>" + stamp, data)
            info = zipfile.ZipInfo(name, when.timetuple()[:6])
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, data)


def _write_book(path: Path, parts: list[dict], rows: list[dict],
                sources: list[tuple[str, object]]) -> None:
    b = _Book()
    readme = b.sheet("Read me", [115], landscape=False)
    _readme(b, readme)
    _inputs(b)
    metrics = b.sheet("Metrics", [46, 34, 13, 13, 13, 14, 14, 14, 66])
    source, totals = _instances(b, rows)
    parts_refs = _parts(b, parts, source)
    other = _other(b)
    measured = {k: sum(r[k] for r in rows) for k in _COUNTS}
    measured["detected"] = sum(measured[name] for name, _ in _MECHANISMS)
    _metrics(b, metrics, parts_refs, other, totals, measured)
    _sources_sheet(b, sources)
    b.wb._sheets.sort(key=lambda ws: ["Read me", "Inputs", "Metrics", "Parts", "Other hardware",
                                      "Instances", "Sources"].index(ws.title))
    b.wb.properties.creator = "ibex-stl"
    b.wb.properties.title = "FMEDA template: Ibex core with the ibex-stl self-test library"
    # No results are stored with the formulas: whoever opens the file calculates.
    b.wb.calculation.fullCalcOnLoad = True
    b.wb.save(path)
    if when := _fixed_time():
        _fix_times(path, when)


def run(cfg: Config, name: str, out: Path | None = None) -> int:
    path = campaign_dir(cfg, name) / "results.db"
    if not path.exists():
        print(f"error: no campaign database at {path}", file=sys.stderr)
        return 1
    con = db.connect(path)
    # As in the report: the analysis may have been run again since.
    db.load_waive(con, waive.read(cfg.faults_dir / "waive.csv"))
    wrong = con.execute("SELECT COUNT(*) FROM waive w JOIN result r ON r.fault_id = w.fault_id "
                        "WHERE r.outcome NOT IN (?, ?)",
                        (db.UNDETECTED_SILENT, db.NOT_INJECTABLE)).fetchone()[0]
    if wrong:
        print(f"error: {wrong} waived faults had an effect in simulation, see the report; "
              f"nothing written", file=sys.stderr)
        return 1
    rows = _measure(cfg, con)
    parts = _by_part(cfg, rows)
    out = out or cfg.build / "fmeda"
    out.mkdir(parents=True, exist_ok=True)
    table, book = out / f"{name}-fmeda.csv", out / f"{name}-fmeda.xlsx"
    _write_csv(table, parts)
    print(f"{len(parts)} parts written to {table}")
    _write_book(book, parts, rows, _sources(cfg, con, name, rows))
    print(f"workbook written to {book}")
    missing = sum(r["no_result"] for r in rows)
    if missing:
        print(f"WARNING: {missing} faults have no result. They count as not detected, and the "
              f"workbook gives no metrics.")
    return 1 if missing else 0
