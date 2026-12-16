# The gate-level flow

The same campaign as the [RTL flow](flow.md), on a gate netlist of the core:
the fault sites are the pins of the cells, not the signals of the RTL.

The two flows stand next to each other. Each has its own fault list,
simulators and results, and neither needs the other to run. They share the
testbench, the simulator's main program, the campaign and the report, so a
figure of one can be set against the same figure of the other.

| step | command | does | writes to `$BUILD/gate` |
| --- | --- | --- | --- |
| netlist | `make gate-netlist` | synthesises the core to gates | `netlist/` |
| fault list | `make gate-faults` | lists the pins, cuts them into chunks | `faults/` |
| simulators | `make gate-sims` | one of the netlist as it is, one per chunk | `sim/` |
| campaign | `make gate-campaign` | one run per fault | `campaign/stl/results.db` |
| report | `make gate-report` | the tables | |
| workbook | `make fmeda` | a spreadsheet for a failure-mode analysis, see [fmeda.md](fmeda.md) | `fmeda/` |

`make gate-netlist` needs Yosys with the slang frontend, as `make waive`
does. The program is the one `make golden` builds. `flow/stlflow/gate` is the
code.

## Why a second flow

The RTL flow sticks signals: the bits of every net and variable that has a
name. That is fast, and close to the source, and it leaves two things open.

- Logic without a name has no fault. What a `case` statement or an
  expression turns into is gates and wires that no signal of the RTL stands
  for. The decoders are mostly that.
- The fault list is not the list of what can break. A net that goes through
  five modules has five names and ten faults; a signal that synthesis takes
  out has faults and no hardware behind them.

A netlist has neither problem: every gate is there once, with every pin. Its
coverage figure is the one that can be weighted by what a block is made of,
which is what a failure-mode analysis (FMEDA) asks for.

The RTL flow stays the one to work with while writing tests: its fault names
are signals of the source, and its campaign has fewer than half the runs.

## The netlist

Yosys reads the same sources as the simulators, and maps the core
(`tb/stl_core.sv`) to its own gate types: `$_AND_`, `$_NAND_`, `$_OR_`,
`$_NOR_`, `$_XOR_`, `$_XNOR_`, `$_ANDNOT_`, `$_ORNOT_`, `$_NOT_`, `$_MUX_`,
flops such as `$_DFFE_PN0P_` (rising clock, reset active low to 0, enable
active high), and one latch, in the clock gate. There is no cell library and
no process: the netlist is what any synthesis would start from, and the
figures do not depend on a library that could not be published with them.
The cells' simulation models are Yosys's own, `simcells.v`.

**The hierarchy is kept until the end.** Every module is synthesised and
mapped on its own, and only then is the design flattened. A cell therefore
stays in the module instance it came from and carries that instance's path
in its name. Coverage by block rests on this; it costs the optimisations
across module boundaries, about one cell in a hundred.

**It is synthesis, not analysis.** `SYNTHESIS` is defined, so the code Ibex
keeps for simulation only (assertions, coverage signals, `$display`) is not
in the netlist. The fault analysis of the RTL flow leaves it in, to see the
design the RTL simulator sees. Keeping the hierarchy needs it out as well:
three of those lines reach into another module, which a module synthesised
on its own cannot do.

**State machines are re-encoded.** Yosys's `synth` gives the four state
machines of the core a one-hot encoding, as it does in Ibex's own synthesis
script: the controller's state is ten flops in the netlist, where the RTL has
four bits. Their faults are those of the netlist, and have no counterpart in
the RTL flow.

**Registers that are the same are one.** Where the RTL keeps a copy of a
register to spread its load, as Ibex does with the instruction in the ID
stage, synthesis keeps one of the two.

**Parameters are fixed.** The netlist has the parameter values
`tb/stl_core.sv` gives as defaults. The testbench sets `BootAddr` on the
module; the netlist's module takes and ignores it. If the two ever differ,
the check below fails.

### Is it the same design?

Before a campaign, the program is run on the RTL simulator and on the
netlist's. Both must end alike, after the same number of cycles, with the
same value on every output of the core in every cycle. That is not a proof
of equivalence, but it is the equivalence the campaign depends on: on this
program, a difference between a faulty run and the fault-free one is the
fault's doing.

The check needs the RTL flow's fault-free simulator (`make sim`). Without it
the campaign runs, and says that the check was skipped.

## The fault list

A fault site is one pin of one cell: every input and every output of every
gate, flop and latch, clock and reset pins included. Each has two faults,
stuck-at-0 and stuck-at-1.

A site is named by the path of its cell and the pin:

```
u_core.u_top.u_ibex_core.ex_block_i.alu_i.U123.A
u_core.u_top.u_ibex_core.cs_registers_i.u_mepc_csr.rdata_q_reg[7].D
```

`u_core` is the core in the testbench, then come the instances of the RTL.
A gate is `U` and a number, counted within its module. A flop is called after
the register bit it holds, with `_reg` added. Where the bit has several names
in its module, the one ending in `_q` is taken, which is what the lowRISC
style calls the output of a flop, and a name that is not a port before one
that is. Synthesis keeps the names of the RTL for this, also on nets that
nothing reads any more.

- **An output pin** is the net it drives: every reader sees the stuck value.
- **An input pin** is that one reader: the cell sees the stuck value, the
  other readers of the net do not.
- **The ports of the core are not sites.** What drives them is outside.
- **Nothing is collapsed.** Equivalent faults, such as an input of an AND
  gate and its output both stuck at 0, are all in the list and all simulated.

`$BUILD/gate/faults/sites.csv` has every site with its unit, instance and
module; `summary.txt` has cells and faults by unit.

### Faults without effect

The analysis of the RTL flow ([flow.md](flow.md#faults-without-effect)) works
on a gate netlist, so it is run on this one as it is. It judges nets; for a
pin:

- an output pin is its net;
- an input pin stuck at the value its net always has changes nothing
  (`CONST0`, `CONST1`). Most of these are pins a module has tied to a
  constant that an optimisation across the boundary would have removed;
- any other input pin can only be seen through its own cell. It is
  `UNOBSERVABLE` when the cell's output is, or when the other pins of the
  cell keep it from the output: the data input that a multiplexer with a
  constant select never takes; the data, enable or clock pin of a flop that
  never loads, or that only ever loads the value it has; the reset pin stuck
  active of a flop that never leaves its reset value.

The proof that some states are never reached
([flow.md](flow.md#states-that-are-never-reached)) is run on this netlist
too, and here it matters more: every pin of a register that keeps its reset
value is a site, where the RTL has one signal. What it proved is in
`$BUILD/gate/faults/proved.txt`. `make gate-faults` takes about twenty
seconds with it.

Of such a register, two kinds of fault stay in the list: the output of a
flop stuck at the value it does not have, and a reset pin stuck inactive,
which leaves the flop with whatever it starts with.

Waived faults are simulated like the others, and the report fails if one of
them does anything but pass silently.

## The simulators

A pin is made to stick by rewriting the netlist. Each chunk's netlist has two
vectors with one bit per pin of the chunk, `sa1` (all 0) and `sa0_n` (all 1),
and each of those pins is wired as

```verilog
(net | sa1[i]) & sa0_n[i]
```

so the pin is at 1 while `sa1[i]` is 1, and at 0 while `sa0_n[i]` is 0.
Nothing in the design drives the vectors. They are forceable, and a fault is
injected by forcing one bit of one of them: `main.cpp` does for a pin exactly
what it does for a signal of the RTL, at the same moment of the run, and
checks it in the same way. `$BUILD/gate/faults/chunks/g000.csv` says which bit
is which pin.

Marking the nets of the netlist forceable would need no rewriting. It was
tried and is not used: a net is not a pin, and the model slows down far more.
With 512 forceable nets it ran at a tenth of the speed it has with 512 pins
wired as above.

`chunk_sites` in `stl.toml` is the number of pins per simulator.

| | cycles per second |
| --- | --- |
| RTL, nothing forceable | 2,300,000 |
| netlist, as it is | 350,000 |
| netlist, 512 pins that can be stuck | 240,000 |
| netlist, all 56,620 pins that can be stuck | about 4,000 |

## A campaign

`make gate-campaign` is the campaign of the RTL flow
([flow.md](flow.md#a-campaign)): the fault-free run on the netlist as it is,
the fault-free run on every chunk's simulator, which has to match it, then
one run per fault. It is interrupted and continued in the same way, and every
run is judged by the program and by the monitor.

## The report

`make gate-report` prints the report of the RTL flow first, read as
[report.md](report.md) says; its units are those of `stl.toml`. Then comes
the table by instance:

```
By instance of the RTL hierarchy
instance                                  cells flops  cells %  faults  waived   cov %  kept %  monitor %
```

| column | |
| --- | --- |
| `cells`, `flops` | the cells of the instance itself, without the instances below it; flops and latches among them |
| `cells %` | its share of all cells of the core |
| `faults`, `waived` | two per pin; those the analysis found without effect |
| `cov %` | detected by the program, of all its faults |
| `kept %` | the same, without the waived faults |
| `monitor %` | detected by the monitor outside the core, of all its faults |

`--blocks-csv <file>` writes the table as CSV.

For a failure-mode analysis, a row is a part of the core: `cells %` stands in
for its share of the failure rate, and the coverage is the diagnostic
coverage of the self-test for it. That stand-in counts every cell alike. With
a cell library the share would be an area; the flow has none. `make fmeda`
writes a workbook that goes on from here, see [fmeda.md](fmeda.md).

## What it gives today

With Yosys 0.68 the core is 16,977 cells, 1,991 flops and one latch among
them, with 56,620 pins: 113,240 faults in 111 chunks. Synthesis takes ten
seconds, the simulators four to seven minutes, and the campaign about 25
minutes on a machine with 48 cores. The simulators take 1 GB, the chunks'
netlists 230 MB.

For the library as it is (162,066 cycles):

| | faults | detected | |
| --- | --- | --- | --- |
| all faults | 113,240 | 101,665 | 89.78 % |
| without the 5,281 waived | 107,959 | 101,665 | 94.17 % |
| all faults, judged by the monitor | 113,240 | 101,790 | 89.89 % |

The same program in the RTL flow detects 56.45 % of 51,224 faults, and
75.97 % of those that are not waived. The two do not contradict
each other: a quarter of the RTL's fault list has no hardware behind it or
counts a net several times, and three quarters of the netlist's faults are in
logic the RTL has no signal for, most of which the tests exercise well.

The second row is the one to take for the diagnostic coverage (DC) of the
library for permanent faults: of the faults not shown to be without effect,
how many are detected. A fault that is neither waived nor detected counts
against it, whether or not it could do harm. The figure rests on what
[assumptions.md](assumptions.md) asks of the system, debug being off among it;
the first row needs no analysis. Neither is a single-point fault metric
(SPFM). That is a figure of a whole hardware element: it weighs faults by
their failure rates and counts every safety mechanism of the element, and the
coverage here is one of the things that go into it.

Of all faults, the weak blocks are the same in both flows: the control and
status registers (74 % of the faults of `cs_registers_i` itself), the prefetch
buffer (51 %), and the four debug registers, which no program can reach. In
the registers much of it is faults without effect, those of the debug logic
among them: without the waived ones `cs_registers_i` is at 92 %, and of the
1,280 faults of the four debug registers 1,024 are waived. In the prefetch
buffer nothing is waived.

## How the flow was checked

- **The netlist against the RTL**, before every campaign, as above.
- **Each chunk against the netlist as it is.** A simulator whose fault-free
  run differs in any cycle is not used. None does: the vectors that stick the
  pins change nothing while they are not forced.
- **Equivalent faults.** Some faults must behave alike by the structure of
  the netlist alone: the output of a cell and the input of the only cell
  that reads it; an input of an AND gate stuck at 0 and its output stuck at 0,
  and the like for the other gates. There are 16,113 such groups of two or
  more faults. In every one, all runs ended in the same cycle with the same
  result, signature and monitor verdict.
- **Waived faults.** All 5,281 passed with no output of the core differing.
- **Against the RTL flow.** The output pin of a flop stuck is the fault on
  the register's bit in the RTL, where the RTL fault is on the register
  itself and not on a port it is copied to. For 3,659 of the 3,810 pins
  whose name is also a signal of the RTL fault list, the two runs are the
  same in result, last cycle and signature. Of the other 151, 64 are a
  different bit under the same number (registers declared `[31:8]` and
  `[31:1]`; with the numbers set right they are the same too), 50 are the
  instruction register, which the RTL has twice and synthesis once, and 8
  belong to the re-encoded state machines. The last 29, on
  `instr_expanded_id_o`, were not traced.

## Limits

- **Stuck-at faults on pins, one at a time.** No bridging, no transition or
  delay faults, no transient faults.
- **Generic gates.** The cells, their number and so the weights are those of
  Yosys's mapping, not of a product's netlist. Coverage measured on another
  netlist of the same RTL will differ.
- **A fault is injected after start-up**, when the program says so, as in the
  RTL flow. A reset pin stuck inactive therefore does nothing in a run: the
  flop was reset before the fault was there.
- **The clock is ideal.** A stuck clock pin stops its flop; nothing models a
  glitch.
- **Equivalence with the RTL is checked by simulation** of the campaign's
  program, not proven.
- **No finer than a module instance.** Within one, a cell has a number, not a
  place in the source.
