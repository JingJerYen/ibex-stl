# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The campaign database: one SQLite file per program.

    program  the program and what a fault-free run of it looks like (one row)
    chunk    one row per simulator: did its fault-free run match the golden one
    fault    every fault of the campaign: a signal, a bit, a stuck value
    result   what happened when the fault was injected; no row = not run yet
    waive    the faults the analysis found to have no effect, and why

Faults carry their unit and declaring module, so coverage can be broken down
either way without going back to the fault list.
"""

from __future__ import annotations

import sqlite3
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS program (
    name            TEXT PRIMARY KEY,
    sha256          TEXT NOT NULL,
    golden_cycles   INTEGER NOT NULL,
    golden_signature TEXT,
    golden_obs_hash TEXT NOT NULL,
    max_cycles      INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS chunk (
    name    TEXT PRIMARY KEY,
    ok      INTEGER NOT NULL,
    detail  TEXT
);
CREATE TABLE IF NOT EXISTS fault (
    id      INTEGER PRIMARY KEY,
    signal  TEXT NOT NULL,
    bit     INTEGER NOT NULL,
    sa      INTEGER NOT NULL,
    unit    TEXT NOT NULL,
    module  TEXT NOT NULL,
    var     TEXT NOT NULL,
    chunk   TEXT NOT NULL,
    UNIQUE (signal, bit, sa)
);
CREATE TABLE IF NOT EXISTS result (
    fault_id        INTEGER PRIMARY KEY REFERENCES fault(id),
    outcome         TEXT NOT NULL,
    end_result      TEXT,
    end_cycle       INTEGER,
    value           TEXT,       -- signature, or mcause for a trap
    obs_differs     INTEGER,    -- did the core's outputs ever differ from the golden run
    obs_first_diff  INTEGER,    -- first cycle they did
    inject_cycle    INTEGER,
    detail          TEXT
);
CREATE TABLE IF NOT EXISTS waive (
    fault_id    INTEGER PRIMARY KEY REFERENCES fault(id),
    reason      TEXT NOT NULL       -- CONST0 | CONST1 | UNOBSERVABLE
);
CREATE INDEX IF NOT EXISTS fault_chunk ON fault(chunk);
"""

# Outcomes of one injected fault.
DETECTED_SIGNATURE = "detected_signature"    # the program's own check failed
DETECTED_TRAP = "detected_trap"              # the program took a trap it did not expect
DETECTED_HANG = "detected_hang"              # the program did not finish in time
ABNORMAL_END = "abnormal_end"                # the run ended, but not with a result
UNDETECTED_OBSERVED = "undetected_observed"  # passed, yet the core's outputs differed
UNDETECTED_SILENT = "undetected_silent"      # passed, and nothing left the core
NOT_INJECTABLE = "not_injectable"            # the simulator could not force the bit
SIM_ERROR = "sim_error"                      # the simulation itself went wrong

OUTCOMES = [DETECTED_SIGNATURE, DETECTED_TRAP, DETECTED_HANG, ABNORMAL_END,
            UNDETECTED_OBSERVED, UNDETECTED_SILENT, NOT_INJECTABLE, SIM_ERROR]


def load_waive(con: sqlite3.Connection, rows: list[tuple[str, int, int, str]]) -> int:
    """Replace the waive table with `rows` (signal, bit, sa, reason)."""
    con.execute("DELETE FROM waive")
    con.executemany("INSERT OR IGNORE INTO waive SELECT id, ? FROM fault "
                    "WHERE signal = ? AND bit = ? AND sa = ?",
                    [(reason, signal, bit, sa) for signal, bit, sa, reason in rows])
    con.commit()
    return con.execute("SELECT COUNT(*) FROM waive").fetchone()[0]


def connect(path: Path) -> sqlite3.Connection:
    path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(path)
    con.execute("PRAGMA journal_mode=WAL")
    con.executescript(SCHEMA)
    return con
