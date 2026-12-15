# The fault-injection flow

How a campaign is put together: the testbench, the fault list, the simulators,
the runs, and the analysis that takes out faults without effect. How to read
the result is in [report.md](report.md).

| step | command | does | writes to `$BUILD` |
| --- | --- | --- | --- |
| fault list | `make faults` | lists the fault sites, cuts them into chunks | `faults/` |
| analysis | `make waive` | finds the faults without effect (optional) | `faults/waive.csv`, `analysis/` |
| simulators | `make sims` | one fault-free, one per chunk | `sim/` |
| program | `make golden` | builds the library, runs it fault-free | `sw/stl/` |
| campaign | `make campaign` | one run per fault | `campaign/stl/results.db` |
| report | `make report` | the tables | |

`stl.toml` configures the flow; `flow/stlflow` is the code, one module per step.

This is the flow at RTL level: a fault site is a bit of a signal. The same
campaign on a gate netlist, where a fault site is a pin of a cell, is a flow
of its own; see [gate.md](gate.md).

## The testbench

`tb/stl_core.sv` is the core alone: one `ibex_top` in the `small`
configuration, with the inputs that are taken to be static tied off. Both the
simulators and the analysis read this file, so what it fixes is the same for
both.

`tb/stl_tb.sv` puts a memory and a control block around it:

| address | |
| --- | --- |
| `0x0002_0000` - `0x0002_0fff` | control block |
| `0x0010_0000` - `0x001f_ffff` | RAM, 1 MiB, loaded from the `+vmem=` file |
| anywhere else | bus error |

A request is granted in the cycle it is made and answered in the next one.
With `+bus_wait=<seed>` the grant is held back in a part of the cycles,
differently for each seed; `make golden` uses this to check that no signature
depends on timing. The interrupts are driven by the program itself, through
the control block. The debug request is not an input of the testbench's core:
`tb/stl_core.sv` ties it to 0.

The reset starts high and then falls. Ibex gates its own clock while it is in
reset, so a flop with an asynchronous reset is only reset by that edge.

`tb/main.cpp` drives clock and reset, injects the fault, and receives every
write to the control block.

### The control block

The program reports through it. The registers and values are defined once, in
`sw/common/stl_regs.h`, for the programs and for `main.cpp`.

| offset | register | a write |
| --- | --- | --- |
| `0x00` | `CHAR_OUT` | prints the low byte |
| `0x08` | `SIM_CTRL` | bit 0 stops the simulation |
| `0x10` | `SIGNATURE` | sets the program's result word |
| `0x14` | `STATUS` | see below |
| `0x18` | `TEST_ID` | names the test the next result belongs to |
| `0x1c` | `TEST_SIG` | logs what that test returned |
| `0x20` | `IRQ` | drives the core's interrupt inputs from the next cycle on |
| `0x24` | `IRQ_LATER` | the same, 64 cycles after the write |
| `0x28` | `GUARD_LO` | first address of the range the write guard allows |
| `0x2c` | `GUARD_HI` | the address after its last; 0 switches the guard off |

A bit of `IRQ` is the interrupt that has that bit in `mip`: 3 software, 7
timer, 11 external, 16 to 30 the fast ones, and 31 for the non-maskable
interrupt. The input is high for as long as the bit is set.

While `GUARD_HI` is not 0, every write to the RAM outside the range is
reported with a line `STL GUARD cycle=... test=... addr=...`; the write is done
and the run goes on. `sw/stl_check` uses it to find a test that writes to
memory that is not its own. Only the first eight are printed.

| `STATUS` value | means |
| --- | --- |
| `"INJT"` | the fault may be injected from here on |
| `"PASS"` | passed; ends the run |
| `"FAIL"` | failed; ends the run |
| `"TRAP"` | unexpected trap, `SIGNATURE` holds `mcause`; ends the run |

The values are ASCII words, any two of which differ in at least 8 bits. The
program writes them on the core that has the fault, and a stuck bit in the
register that holds the word, or on the way to the bus, changes one bit of it.
`main.cpp` therefore takes a word that is one bit away from a value to be that
value. Any other word ends the run as `BADSTATUS`.

### What a run prints

Every line about the run starts with `STL`, an event and `key=value` fields:

```
STL ARMED cycle=0 signal=... bit=0 sa=0
STL INJECT cycle=176 signal=... bit=0 sa=0
STL SIG cycle=3176 test=1 value=0xa24fcfec
STL END cycle=3188 result=FAIL test=1 signature=0xa24fcfec obs_hash=0x... obs=differs obs_first_diff=3176
```

`result` is `PASS`, `FAIL`, `TRAP`, `TIMEOUT` (the cycle limit was reached),
`BADSTATUS`, or `STOPPED` (the simulation was stopped without a status).
`Vstl_tb --help` lists the options.

### A second judge: the monitor

`result` is what the program says, and the program runs on the core that has
the fault. A fault that breaks a test can break the comparison of its result
as well, or send the program past the tests to the place where it reports a
pass.

A system can leave the judgement to something the fault does not reach: a
watchdog or monitor that is sent every result and checks it. `main.cpp` has a
model of one. It adds nothing to the testbench and asks nothing of the
program: it watches the writes to `TEST_ID`, `TEST_SIG` and `STATUS` that the
program makes anyway, and takes for a pass only this:

- every test of its list reports once, in the order of the list;
- every result is 0;
- a report comes no sooner than its lower bound and no later than its upper
  bound after the one before, or after reset for the first;
- then the program reports a pass, no later than the upper bound after the
  last result.

The run itself is not changed and ends as the program has it end. The monitor's
verdict is one more field of the `END` line:

```
STL END cycle=3083 result=PASS test=1 signature=0x00000000 monitor=count obs_hash=...
```

| `monitor=` | |
| --- | --- |
| `pass` | all of the above |
| `value` | a result that was not 0 |
| `order` | a test out of turn, twice, or one too many |
| `count` | a pass before every test had reported |
| `early`, `late` | a report, or the pass, outside the window |
| `nopass` | no rule broken, but no pass either: the program reported a failure or a trap, or nothing |

The list and the window are options of the simulator (`--monitor-tests`,
`--monitor-min`, `--monitor-max`); without the first there is no monitor. A
campaign sets them from the fault-free run, below.

`rtl/stl_monitor.sv` is such a monitor as a block of a system, with registers
of its own; see [monitor.md](monitor.md). The testbench does not use it.

### The outputs of the core

Every cycle `main.cpp` folds the outputs of `stl_core` into a hash: the two bus
requests, with address, strobes and write data while they are valid, and the
status outputs (sleep, alerts, double fault). With `--obs-out` the hashes are
written to a file, with `--obs-ref` they are compared with one, and the first
cycle that differs is reported. This is the comparison a lockstep core makes,
used here to tell whether a fault reached the boundary of the core, whatever
the program concluded.

## The fault list

A fault is one bit of one RTL signal held at 0 or 1, from the moment the
program writes `"INJT"` until the end of the run.

`make faults` elaborates the design with pyslang and lists every net and
variable below the instance `scope` in `stl.toml`, with every element of an
unpacked array as a signal of its own. A signal of width w stands for 2w
faults. Generate branches the configuration does not select contribute nothing.

Signals matching `exclude` are left out, and each fault is put under the first
`[[faults.unit]]` whose prefix matches its path: the unit it is reported under.

## The simulators

A signal can only be forced if Verilator was told so when the model was built,
with `forceable` in a `.vlt` file, and every such signal makes the model
slower: with all of them forceable the model is about a thousand times slower
than with none. The signals are therefore cut into chunks of `chunk_signals`
(50) variables, and each chunk becomes a simulator of its own. A module's
variable is forceable in all instances of the module or in none, so the
instances stay together; an array counts once.

Everything that is not forceable is left to Verilator's optimiser, which may
merge it with what drives it. A force still reaches only the readers of the
forced signal: [forceable.md](forceable.md) shows why, on a toy design.

`make sims` builds them all, and a fault-free one called `golden`.

## A campaign

`make campaign` does three things.

1. **The fault-free run.** The program is run on `golden`. It has to pass. Its
   length sets the cycle limit for the faulty runs, `hang_factor` times as
   long, and the hashes of its outputs are kept as the reference. The tests it
   reports, in their order, are what the monitor expects of every other run,
   and the monitor's window is `monitor_window` in `stl.toml` applied to the
   shortest and the longest time between two of its reports: half the
   shortest to one and a half times the longest.
2. **A check of every simulator.** Each chunk's simulator runs the program
   without a fault and must behave exactly like `golden`: same result, same
   length, same outputs in every cycle, and a pass from the monitor. One that
   does not is not used: its
   faults get no result, the campaign fails, and the report counts them as not
   detected.
3. **One run per fault**, on the simulator of its chunk. The fault is forced
   through VPI and read back to make sure it took.

Results go into the database as they come in. A campaign that was interrupted
continues where it stopped; `make campaign RUN_FLAGS=--fresh` starts over, which
is needed after the program or the fault list has changed. Other flags
(`PYTHONPATH=flow python3 -m stlflow run --help`) limit a run to some chunks or to a number of
faults per chunk, for a quick look.

How a run is classified is in [report.md](report.md#the-outcomes).

## Faults without effect

Many faults cannot be detected by any program, because they change nothing
that leaves the core: the logic of a feature the configuration switches off, a
bit that never changes held at the value it has anyway. Counting them as
undetected says nothing about the library.

`make waive` finds such faults without simulation. It synthesises
`tb/stl_core.sv` to a gate netlist with Yosys and gives a fault one of these
reasons, or none:

| reason | meaning |
| --- | --- |
| `CONST0`, `CONST1` | the bit always has this value, so holding it there changes nothing |
| `UNOBSERVABLE` | nothing the bit can change ever reaches an output of `stl_core` |

- A bit is constant if it comes out as 0 or 1 whatever the inputs of `stl_core`
  do. For flops this is an induction over the reset values.
- A bit is observable if a walk back from the outputs reaches it. The walk
  stops where no difference can pass, such as the input a multiplexer with a
  constant select does not take.

`flow/stlflow/waive.py` describes both in full. The analysis only waives what
it can show; in doubt a fault is kept.

### Declared, not found

The analysis reasons one bit at a time. It cannot see that a state machine
never reaches some of its states, and so not that the core never enters debug
mode, although `tb/stl_core.sv` ties the debug request to 0.

`stl.toml` can state what the analysis cannot find: `[[analysis.declared]]`
gives a reason of its own name, why it holds, and the paths it holds below.
Every fault below such a path is waived under that reason, unless the analysis
has a reason itself. There is one entry:

| reason | paths | why |
| --- | --- | --- |
| `DEBUG_OFF` | the registers `dpc`, `dscratch0`, `dscratch1` | written and read by CSR instructions that are illegal outside debug mode, and `dpc` used by `dret`, which is illegal there too: whatever they hold, nothing gets to see it |

`dcsr` is left in: its `step` and `ebreakm` bits act outside debug mode, and a
fault can set them. So is the debug logic of the controller.

A declared reason is an argument made by hand, where the others are computed.
It is only as good as the argument, which is why it is in the configuration,
with its reason, and not in the code.

### The check

Waiving changes the report and nothing else. The waived faults are injected
like any other, as a check on the analysis and on what is declared: each must
pass with no output of the core differing in any cycle. One that does anything
else is reported as an error.

## Programs

`make sw PROG=<name>` builds `sw/<name>/` with the start-up code in
`sw/common/` into `$BUILD/sw/<name>/`:

```
sources -> gcc -> .elf -> objcopy -> .bin -> scripts/bin2vmem.py -> .vmem
```

The `.vmem` file is what `$readmemh` loads into the RAM: one 32-bit word per
line, counted from the bottom of the RAM, where a program is linked to start.
A long run of zeros is left out and the word after it given its address, so a
program with something at the far end of the RAM stays small. `.dis` is the
disassembly.

`sw/smoke/` is a small C program for trying the testbench; `sw/stl/` is the
library; `sw/stl_check/` checks that the library's tests leave the caller's
registers and memory alone (see
[library.md](library.md#the-check-of-the-library)). A program named in
`STL_USERS` in the Makefile is linked with the library's tests.
