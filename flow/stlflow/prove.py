# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Prove which bits never change, with a SAT solver.

waive.py finds the constants that follow from one bit at a time. It does not
see that a state machine never enters some of its states, and so not that a
register only written in such a state keeps its reset value for ever. Here
the same induction is done with a SAT solver, which reasons about all bits
together.

The flops that keep their reset value
    The candidates are all flops with a constant reset value. Nobody chooses
    them.

    Take a set S of candidates. The solver is given one cycle of the
    design: the flops of S have their reset values, every other flop and
    every input is free, and the logic computes the next value of each flop.
    The question is whether any flop of S can get another value. If the
    solver finds a way, the flops that changed are taken out of S and the
    question is asked again. If it finds none, S is proved: its flops have
    their values after reset, and no step leads from a state in which they
    have them to one in which they do not.

    S only shrinks, and what is left is the largest set that can be proved
    this way, whatever the order of the answers: a flop is only taken out
    when it changes in a step from a state where all of the proved set
    holds.

    To get there in few questions, each answer of the solver is handed to a
    simulator, which runs many short simulations that start near the
    solver's state, with the flops of S at their values, and takes out every
    flop of S that changes in one of them. Before the first question,
    simulations from the reset state and from random states do the same.

The gates that follow from them
    With the proved flops at their values, a gate is a constant if no value
    of the other flops and of the inputs makes its output anything else. A
    random simulation finds the gates that might be. For each of them the
    solver is given the logic the gate depends on and asked for a way to get
    the other value. These questions are small and do not depend on each
    other. One the solver does not answer in a minute is given up, and its
    gate is not called a constant.

The model of the design
    One step is one clock edge. What it leaves open, it leaves open towards
    more behaviour, so that what is proved holds for the real design:

      - the inputs can do anything in every cycle, the reset included;
      - a flop without a constant reset value starts with any value;
      - at an edge each clock either ticks or does not, so a gated clock
        that stays off is covered, and so is every flop keeping its value;
      - an asynchronous reset is seen at the next edge;
      - undriven bits, cells that are not modelled and gates on a
        combinational loop have any value, a new one in every cycle and for
        every gate that reads them.

    The reset state is the one waive.py starts from: every flop with a
    constant reset value has it, which is true once the design has been
    reset.

The solver is a SAT solver that takes a DIMACS file and prints a model: by
default `yices-sat`, which is in the OSS CAD Suite like Yosys. The simulator
is a second implementation of the same model, and it has to reproduce every
step the solver finds, which checks the clauses against it.
"""

from __future__ import annotations

import multiprocessing
import os
import random
import resource
import shlex
import shutil
import subprocess
import time
from pathlib import Path

from .netlist import AND, ANDNOT, BUF, MUX, NAND, NOR, NOT, OR, ORNOT, XNOR, XOR, Netlist
from .waive import _INV, _TABLES, X, _ordered, constants

LANES = 256            # simulations run side by side, one per bit of a Python integer
RESET_FRAMES = 200     # length of the simulation from the reset state
ROUND_FRAMES = 4       # length of the short runs near a state
DRY_ROUNDS = 3         # rounds in a row that find nothing, before the solver is asked again
SAMPLES = 64           # random states (times LANES) a gate has to be constant in
WORKERS = 8            # processes that share the questions about the gates
GATE_SECONDS = 60      # CPU time the solver gets for one question about a gate
TRUE, FALSE = 1, -1    # literals; variable 1 is true


def _evaluate(gates: list, v: bytearray) -> None:
    """Compute every gate from values that are 0, 1 or X."""
    for op, y, ins in gates:
        if op == MUX:
            s = v[ins[2]]
            if s == X:
                a = v[ins[0]]
                v[y] = a if a == v[ins[1]] else X
            else:
                v[y] = v[ins[s]]
        elif op == NOT:
            v[y] = _INV[v[ins[0]]]
        elif op == BUF:
            v[y] = v[ins[0]]
        else:
            v[y] = _TABLES[op][v[ins[0]] * 3 + v[ins[1]]]


class Model:
    """The netlist prepared for the proof: what is free, what is computed."""

    def __init__(self, nl: Netlist, val: bytearray):
        self.nl = nl
        order, looped = _ordered(nl)
        # An undriven or `x` bit is one bit in the netlist. Its readers need
        # not see the same value, so here each gets a free bit of its own.
        self.size = nl.size
        self.gates = []
        own: list[int] = []
        for op, y, ins in order:
            if val[y] != X:
                continue
            for _ in range(ins.count(nl.x)):
                own.append(self.size)
                ins = ins[:ins.index(nl.x)] + (self.size,) + ins[ins.index(nl.x) + 1:]
                self.size += 1
            self.gates.append((op, y, ins))
        self.val = val + bytearray([X]) * (self.size - nl.size)    # the constants so far
        driven = {y for _, y, _ in order} | {f.q for f in nl.flops}
        used = {b for _, _, ins in nl.gates for b in ins}
        for f in nl.flops:
            used.update(b for b in (f.d, f.clk, f.enable, f.reset) if b is not None)
        used.update(nl.outputs)
        opaque_out = {o for _, outs in nl.opaque for o in outs}
        # Bits that can have any value in every cycle.
        free = (used - driven) | set(nl.inputs) | opaque_out | set(looped) | {nl.x}
        self.free = sorted(b for b in free if val[b] == X) + own
        self.flops = [f for f in nl.flops if val[f.q] == X]
        self.looped = len(looped)
        # The reset state. A reset that can never be active resets nothing.
        self.start: dict[int, int] = {
            f.q: f.value for f in self.flops
            if f.value is not None and val[f.reset] != 1 - f.reset_on}
        # The flops of one register, as far as the names tell: a flop is put
        # with the others of the first wire it has a bit of.
        word: dict[int, int] = {}
        for i, bits in enumerate(nl.names.values()):
            for b in bits:
                word.setdefault(b, i)
        self.word = {f.q: word.get(f.q, -1 - i) for i, f in enumerate(self.flops)}
        inputs = set(nl.inputs)
        self.resets = {f.reset: f.reset_on for f in nl.flops if f.reset in inputs}


# --- simulation -------------------------------------------------------------

_EXPR = {
    AND: "v[{0}] & v[{1}]", OR: "v[{0}] | v[{1}]", XOR: "v[{0}] ^ v[{1}]",
    XNOR: "~(v[{0}] ^ v[{1}]) & M", NAND: "~(v[{0}] & v[{1}]) & M",
    NOR: "~(v[{0}] | v[{1}]) & M", ANDNOT: "v[{0}] & ~v[{1}]", ORNOT: "(v[{0}] | ~v[{1}]) & M",
    NOT: "~v[{0}] & M", BUF: "v[{0}]", MUX: "v[{0}] & ~v[{2}] | v[{1}] & v[{2}]",
}


class Simulator:
    """LANES runs of the model at once. Bit i of v[b] is bit b in run i."""

    def __init__(self, model: Model, seed: int):
        self.model = model
        self.rng = random.Random(seed)
        self.mask = (1 << LANES) - 1
        # The runs in which a flop is changed more often than an input is.
        self._quarter = self.mask >> LANES // 4 << LANES // 4 * 3
        self._half = self.mask >> LANES // 2 << LANES // 4
        self.v = [0] * model.size
        for b in range(model.size):
            if model.val[b] == 1:
                self.v[b] = self.mask
        lines = ["def logic(v, M):"]
        lines += [f" v[{y}] = " + _EXPR[op].format(*ins) for op, y, ins in model.gates]
        # All flops take their next value at once; t[i] says in which runs
        # clock i ticks.
        self.clocks = {c: i for i, c in enumerate(dict.fromkeys(f.clk for f in model.flops))}
        lines += ["def edge(v, M, any, t):"]
        after = []
        for i, f in enumerate(model.flops):
            load = f"t[{self.clocks[f.clk]}]"
            if f.enable is not None:
                load += f" & v[{f.enable}]" if f.enable_on else f" & ~v[{f.enable}]"
            nxt = f"(v[{f.d}] & {load} | v[{f.q}] & ~({load}))"
            if f.reset is not None:
                r = f"v[{f.reset}]" if f.reset_on else f"(~v[{f.reset}] & M)"
                if f.value is None:
                    nxt = f"({nxt} & ~{r} | any() & {r})"
                else:
                    nxt = f"({nxt} | {r})" if f.value else f"({nxt} & ~{r})"
            lines.append(f" n{i} = {nxt}")
            after.append(f" v[{f.q}] = n{i}")
        scope: dict = {}
        exec(compile("\n".join(lines + after + [" pass"]), "<simulator>", "exec"), scope)
        self._logic, self._edge = scope["logic"], scope["edge"]

    def _any(self) -> int:
        return self.rng.getrandbits(LANES)

    def _near(self, value: int, flop: bool = False) -> int:
        """`value` in run 0, and flipped in some of the other runs: an input
        in one run of sixteen; a flop in one of sixteen, one of four or every
        other run, depending on the run."""
        flip = self._any() & self._any()
        if flop:
            flip = flip & (self._half | self._any() & self._any()) | self._any() & self._quarter
        else:
            flip &= self._any() & self._any()
        return self.mask * value ^ flip & ~1

    def from_reset(self, frames: int, expect: dict[int, int]) -> None:
        """Simulate from the reset state with random inputs, and take out of
        `expect` every flop that leaves its value."""
        for f in self.model.flops:
            value = self.model.start.get(f.q)
            self.v[f.q] = self._any() if value is None else self.mask * value
        self._run(frames, expect, None)

    def around(self, expect: dict[int, int], state: dict[int, int],
               first: tuple[dict[int, int], dict[int, int]] | None) -> int:
        """Simulate short runs from states in which the flops of `expect`
        have their values, and take out of `expect` every flop that leaves
        its value. Returns the number of rounds.

        Run 0 starts in `state`, with `first` as the free bits and the ticks
        of its first cycle: the step the solver found. The others start near
        it: some of the other flops flipped, and here and there a whole
        register filled with ones or zeros, which is what makes a counter
        carry. A flop `state` does not name is random. Every flop that is
        taken out is free in the next round, so the rounds go on until some
        of them in a row take out nothing."""
        rounds = dry = 0
        while dry < DRY_ROUNDS:
            rounds += 1
            before = len(expect)
            fill: dict[int, tuple[int, int]] = {}
            for f in self.model.flops:
                value = state.get(f.q)
                if f.q in expect:
                    self.v[f.q] = self.mask * expect[f.q]
                    continue
                w = self.model.word[f.q]
                if w not in fill:
                    ones = self._any() & self._any() & self._any() & ~1
                    fill[w] = ones, self._any() & self._any() & self._any() & ~1 & ~ones
                ones, zeros = fill[w]
                near = self._any() if value is None else self._near(value, True)
                self.v[f.q] = (near | ones) & ~zeros
            self._run(ROUND_FRAMES, expect, first)
            dry = dry + 1 if len(expect) == before else 0
        return rounds

    def _inputs(self, ticks: list[int], first=None) -> None:
        v, mask, model = self.v, self.mask, self.model
        for b in model.free:
            v[b] = self._any()
        for b, active in model.resets.items():
            # Mostly out of reset: in one cycle of 64, some of the runs are reset.
            pulse = self._any() & self._any() if self.rng.randrange(64) == 0 else 0
            v[b] = pulse if active else ~pulse & mask
        for i in self.clocks.values():
            ticks[i] = self._any() | self._any() | self._any()
        if first:
            free, tick = first
            for b, value in free.items():
                v[b] = self._near(value)
            for c, value in tick.items():
                ticks[self.clocks[c]] = self._near(value)

    def _run(self, frames: int, expect: dict[int, int], first) -> None:
        v, mask = self.v, self.mask
        ticks = [mask] * len(self.clocks)
        for frame in range(frames):
            self._inputs(ticks, first if frame == 0 else None)
            self._logic(v, mask)
            self._edge(v, mask, self._any, ticks)
            for q in [q for q, value in expect.items() if v[q] != mask * value]:
                del expect[q]

    def sample(self, fixed: dict[int, int]) -> list[int]:
        """One cycle of the logic in random states with the flops of `fixed`
        at their values."""
        for f in self.model.flops:
            value = fixed.get(f.q)
            self.v[f.q] = self._any() if value is None else self.mask * value
        self._inputs([0] * len(self.clocks))
        self._logic(self.v, self.mask)
        return self.v


# --- the questions for the solver ----------------------------------------------

class Logic:
    """Boolean variables and the gates between them, as clauses. A gate with
    constant inputs is not built: its output is the constant, or one of its
    inputs. A literal is a variable's number, negative if it is inverted."""

    def __init__(self):
        self.vars = 1
        self.clauses: list[str] = ["1 0"]
        # For the output of a gate: where its clauses are, and its inputs.
        self.made: dict[int, tuple[int, int, tuple[int, ...]]] = {}
        self._and: dict[tuple[int, int], int] = {}
        self._xor: dict[tuple[int, int], int] = {}
        self._mux: dict[tuple[int, int, int], int] = {}

    def new(self) -> int:
        self.vars += 1
        return self.vars

    def _make(self, ins: tuple[int, ...], clauses: list[str]) -> int:
        y = self.new()
        self.made[y] = len(self.clauses), len(clauses), ins
        self.clauses += [c.replace("y", str(y)) for c in clauses]
        return y

    def and_(self, a: int, b: int) -> int:
        if a == FALSE or b == FALSE or a == -b:
            return FALSE
        if a == TRUE or a == b:
            return b
        if b == TRUE:
            return a
        key = (a, b) if a < b else (b, a)
        y = self._and.get(key)
        if y is None:
            y = self._and[key] = self._make((a, b), [f"-y {a} 0", f"-y {b} 0", f"y {-a} {-b} 0"])
        return y

    def xor_(self, a: int, b: int) -> int:
        if a == FALSE:
            return b
        if a == TRUE:
            return -b
        if b == FALSE:
            return a
        if b == TRUE:
            return -a
        if a == b:
            return FALSE
        if a == -b:
            return TRUE
        sign = (a < 0) != (b < 0)
        a, b = abs(a), abs(b)
        key = (a, b) if a < b else (b, a)
        y = self._xor.get(key)
        if y is None:
            y = self._xor[key] = self._make((a, b), [f"-y {a} {b} 0", f"-y {-a} {-b} 0",
                                                      f"y {-a} {b} 0", f"y {a} {-b} 0"])
        return -y if sign else y

    def mux(self, a: int, b: int, s: int) -> int:
        """b if s else a."""
        if s == TRUE:
            return b
        if s == FALSE or a == b:
            return a
        if s < 0:
            a, b, s = b, a, -s
        if a == FALSE:
            return self.and_(s, b)
        if a == TRUE:
            return -self.and_(s, -b)
        if b == FALSE:
            return self.and_(-s, a)
        if b == TRUE:
            return -self.and_(-s, -a)
        if a == -b:
            return self.xor_(s, a)
        key = (a, b, s)
        y = self._mux.get(key)
        if y is None:
            y = self._mux[key] = self._make((a, b, s), [f"{-s} {-b} y 0", f"{-s} {b} -y 0",
                                                         f"{s} {-a} y 0", f"{s} {a} -y 0"])
        return y

    def gate(self, op: int, x: list[int]) -> int:
        if op == AND:
            return self.and_(x[0], x[1])
        if op == OR:
            return -self.and_(-x[0], -x[1])
        if op == XOR:
            return self.xor_(x[0], x[1])
        if op == XNOR:
            return -self.xor_(x[0], x[1])
        if op == NAND:
            return -self.and_(x[0], x[1])
        if op == NOR:
            return self.and_(-x[0], -x[1])
        if op == ANDNOT:
            return self.and_(x[0], -x[1])
        if op == ORNOT:
            return -self.and_(-x[0], x[1])
        if op == NOT:
            return -x[0]
        if op == BUF:
            return x[0]
        return self.mux(x[0], x[1], x[2])

    def cone(self, l: int) -> list[str]:
        """The clauses of the gates literal `l` depends on."""
        out = ["1 0"]
        seen: set[int] = set()
        todo = [abs(l)]
        while todo:
            y = todo.pop()
            if y in seen or y not in self.made:
                continue
            seen.add(y)
            at, n, ins = self.made[y]
            out += self.clauses[at:at + n]
            todo.extend(abs(i) for i in ins)
        return out


def _frame(model: Model, logic: Logic, fixed: dict[int, int]) -> list[int]:
    """One cycle of the logic: the literal of every bit. The flops of `fixed`
    have their values, every other flop is free."""
    lit = [0] * model.size
    for b in range(model.size):
        if model.val[b] != X:
            lit[b] = TRUE if model.val[b] else FALSE
    for b in model.free:
        lit[b] = logic.new()
    for f in model.flops:
        value = fixed.get(f.q)
        lit[f.q] = logic.new() if value is None else TRUE if value else FALSE
    for op, y, ins in model.gates:
        lit[y] = logic.gate(op, [lit[b] for b in ins])
    return lit


def _solve(command: list[str], vars: int, clauses: list[str], seconds: int = 0
           ) -> set[int] | None:
    """Run the solver. Returns the variables that are true in the model it
    found, or None if there is none. With `seconds`, the solver is stopped
    when it has used that much CPU time, and TimeoutError is raised."""
    text = f"p cnf {vars} {len(clauses)}\n" + "\n".join(clauses) + "\n"
    limit = (lambda: resource.setrlimit(resource.RLIMIT_CPU, (seconds, seconds))) if seconds \
        else None
    try:
        run = subprocess.run([*command, "/dev/stdin"], input=text, capture_output=True, text=True,
                             preexec_fn=limit)
    except FileNotFoundError:
        raise RuntimeError(f"cannot run the solver '{command[0]}'") from None
    if seconds and run.returncode < 0:
        raise TimeoutError
    # "sat" and the literals, as yices-sat prints them, or the "s" and "v"
    # lines of the SAT competitions.
    words = (run.stdout.replace("s UNSATISFIABLE", "unsat").replace("s SATISFIABLE", "sat")
             .replace("\nv ", " ").split())
    if words[:1] == ["unsat"]:
        return None
    if words[:1] != ["sat"] or len(words) < 2:
        raise RuntimeError(f"{command[0]} gave no answer: "
                           f"{(run.stdout + run.stderr).strip()[:200]}")
    return {int(w) for w in words[1:] if w[0] != "-"}


class Step:
    """One cycle of the design and the next value of every flop, as clauses."""

    def __init__(self, model: Model, command: list[str]):
        logic = Logic()
        self.lit = _frame(model, logic, {})
        self.state = {f.q: self.lit[f.q] for f in model.flops}
        self.tick: dict[int, int] = {}
        self.next = {}
        for f in model.flops:
            load = self.tick.get(f.clk)
            if load is None:
                load = self.tick[f.clk] = logic.new()
            if f.enable is not None:
                e = self.lit[f.enable]
                load = logic.and_(load, e if f.enable_on else -e)
            nxt = logic.mux(self.lit[f.q], self.lit[f.d], load)
            if f.reset is not None:
                r = self.lit[f.reset]
                value = logic.new() if f.value is None else TRUE if f.value else FALSE
                nxt = logic.mux(nxt, value, r if f.reset_on else -r)
            self.next[f.q] = nxt
        self.vars = logic.vars
        self._clauses = logic.clauses
        self._command = command

    def ask(self, expect: dict[int, int]):
        """The flops of `expect` have their values; can one of them get
        another value at the next edge? Returns None if not, or a function
        that gives the value of a literal in the step the solver found."""
        holds = [f"{self.state[q] if value else -self.state[q]} 0" for q, value in expect.items()]
        changed = []
        for q, value in expect.items():
            l = -self.next[q] if value else self.next[q]
            if l == TRUE:
                raise RuntimeError("a flop leaves its reset value in every step")
            if l != FALSE:
                changed.append(l)
        if not changed:
            return None
        true = _solve(self._command, self.vars,
                      [*self._clauses, *holds, " ".join(map(str, changed)) + " 0"])
        if true is None:
            return None
        return lambda l: int(l in true if l > 0 else -l not in true)


def _flops(model: Model, sim: Simulator, solver: list[str], log: list[str], t0: float
           ) -> dict[int, int]:
    """The flops that never leave their reset value, with that value."""
    expect = dict(model.start)
    log.append(f"flops: {len(expect)} of {len(model.flops)} have a constant reset value")
    sim.from_reset(RESET_FRAMES, expect)
    log.append(f"{len(expect)} left after {LANES} random runs of {RESET_FRAMES} cycles from reset "
               f"({time.time() - t0:.0f} s)")
    rounds = sim.around(expect, {}, None)
    log.append(f"{len(expect)} left after {rounds} rounds of short runs from random states "
               f"({time.time() - t0:.0f} s)")
    step = Step(model, solver)
    questions = 0
    while True:
        questions += 1
        value = step.ask(expect)
        if value is None:
            break
        before = len(expect)
        changed = [q for q, v in expect.items() if value(step.next[q]) != v]
        rounds = sim.around(expect, {q: value(l) for q, l in step.state.items()},
                            ({b: value(step.lit[b]) for b in model.free},
                             {c: value(l) for c, l in step.tick.items()}))
        if any(q in expect for q in changed):
            raise RuntimeError("the simulator does not follow the solver's answer")
        log.append(f"question {questions}: {before - len(expect)} flops changed in {rounds} "
                   f"rounds, {len(expect)} left ({time.time() - t0:.0f} s)")
    log.append(f"proved after {questions} questions of {step.vars} variables: {len(expect)} "
               f"flops never leave their reset value ({time.time() - t0:.0f} s)")
    return expect


_question = None    # what the processes of _gates() answer


def _answer(l: int) -> bool | None:
    try:
        return _question(l)
    except TimeoutError:
        return None


def _gates(model: Model, sim: Simulator, solver: list[str], flops: dict[int, int],
           log: list[str], t0: float) -> dict[int, int]:
    """The gates that are constant while `flops` have their values."""
    known = bytearray(model.val)
    for q, value in flops.items():
        known[q] = value
    _evaluate(model.gates, known)
    found = {y: known[y] for _, y, _ in model.gates if known[y] != X}
    log.append(f"gates: {len(found)} of {len(model.gates)} follow from those flops one bit at a "
               f"time ({time.time() - t0:.0f} s)")

    # The rest: constant in every random state, to begin with.
    zero = [y for _, y, _ in model.gates if known[y] == X]
    one = list(zero)
    for _ in range(SAMPLES):
        v = sim.sample(flops)
        zero = [y for y in zero if not v[y]]
        one = [y for y in one if v[y] == sim.mask]
    maybe = {**dict.fromkeys(zero, 0), **dict.fromkeys(one, 1)}
    log.append(f"{len(maybe)} more are constant in {SAMPLES * LANES} random states "
               f"({time.time() - t0:.0f} s)")

    # Is there a state and an input for which the gate has the other value?
    logic = Logic()
    lit = _frame(model, logic, flops)
    ask: dict[int, list[int]] = {}      # the literal that must be impossible -> gates
    for y, value in maybe.items():
        l = -lit[y] if value else lit[y]
        if l == FALSE:
            found[y] = value
        elif l != TRUE:
            ask.setdefault(l, []).append(y)
    # The questions do not depend on each other: several processes share
    # them, each with the logic as it is now.
    global _question
    _question = lambda l: _solve(solver, logic.vars, [*logic.cone(l), f"{l} 0"],
                                 GATE_SECONDS) is None
    with multiprocessing.get_context("fork").Pool(min(WORKERS, os.cpu_count() or 1)) as pool:
        answers = pool.map(_answer, ask, 16)
    proved = [l for l, constant in zip(ask, answers) if constant]
    for l in proved:
        for y in ask[l]:
            found[y] = maybe[y]
    log.append(f"proved with {len(ask)} questions: {sum(len(ask[l]) for l in proved)} of them "
               f"are constant whatever the other flops and the inputs are "
               f"({time.time() - t0:.0f} s)")
    if None in answers:
        # Not proved is not constant: the gate is left as it was.
        log.append(f"{answers.count(None)} questions were given up after {GATE_SECONDS} s of "
                   f"CPU time each")
    return found


def find_solver(command: str, yosys: str) -> list[str]:
    """The solver's command line; the program is on the PATH or next to Yosys."""
    words = shlex.split(command)
    found = shutil.which(words[0])
    if not found and (exe := shutil.which(yosys)):
        found = shutil.which(words[0], path=str(Path(exe).resolve().parent))
    if not found:
        raise RuntimeError(f"cannot find the solver '{words[0]}'. The analysis needs a SAT "
                           f"solver that takes a DIMACS file and prints a model (yices-sat of "
                           f"the OSS CAD Suite); set $STL_SOLVER or `solver` in [analysis].")
    return [found, *words[1:]]


def prove(nl: Netlist, solver: list[str], seed: int = 1) -> tuple[bytearray, list[str]]:
    """The value of every bit (0, 1 or X) with the bits that were proved
    constant here, and lines that say how the proof went."""
    t0 = time.time()
    val, _ = constants(nl)
    model = Model(nl, val)
    log: list[str] = []
    if model.looped:
        log.append(f"{model.looped} gates are on a combinational loop; their outputs are free")
    sim = Simulator(model, seed)
    flops = _flops(model, sim, solver, log, t0)
    gates = _gates(model, sim, solver, flops, log, t0)
    for b, value in {**flops, **gates}.items():
        if b < nl.size:
            val[b] = value
    return val, log


def run(nl: Netlist, cfg, work: Path) -> tuple[bytearray, list[str]]:
    """prove(), with the solver of the configuration. Writes how the proof
    went to `work`/proof.log, and what was proved to `work`/proved.txt, one
    line per wire with a name."""
    before, _ = constants(nl)
    val, log = prove(nl, find_solver(cfg.solver, cfg.yosys))
    flops = {f.q for f in nl.flops}
    new = {b for b in range(nl.size) if val[b] != before[b]}
    lines = []
    for name, bits in sorted(nl.names.items()):
        hit = [i for i, b in enumerate(bits) if b in new]
        if hit:
            value = "".join(str(val[b]) if b in new else "-" for b in reversed(bits))
            kind = "flop" if all(bits[i] in flops for i in hit) else "net"
            lines.append(f"{kind:<5}{name}  {value}")
    work.mkdir(parents=True, exist_ok=True)
    (work / "proof.log").write_text("\n".join(log) + "\n")
    (work / "proved.txt").write_text(
        "Bits proved to be constant, by name. One digit per bit, the last one is\n"
        "bit 0; `-` is a bit that was not proved, or that needs no proof.\n\n"
        + "\n".join(lines) + "\n")
    summary = (f"proved constant with the solver: {len(new)} more bits, "
               f"{len(new & flops)} of them flops (listed in {work / 'proved.txt'})")
    return val, [*log, summary]
