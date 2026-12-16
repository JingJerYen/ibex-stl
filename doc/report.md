# Reading the report

`make report` prints what a campaign found. This page explains the tables, what
each outcome says about the library, and how to dig further. It is written for
a campaign on the RTL. `make gate-report` prints the same tables for one on the
gate netlist, and one more; see [gate.md](gate.md#the-report).

The figures used as examples are from the library in the configuration `small`, with nine
tests, and with the analysis of faults without effect (`make waive`) run. They
are here to show how to read a report, not as a result to quote.

## Getting it

```sh
make report                                   # the tables
make report REPORT_FLAGS="--csv faults.csv"   # and one row per fault
```

Everything the report prints comes from one SQLite file,
`$BUILD/campaign/stl/results.db`. The queries further down run on it directly:

```sh
sqlite3 -header -column ../ibex-build/campaign/stl/results.db
```

| table | holds |
| --- | --- |
| `fault` | one row per fault: `signal`, `bit`, `sa` (0 or 1), `unit`, `module`, `chunk` |
| `result` | what happened to it: `outcome`, `end_result`, `end_cycle`, `value`, `test`, `obs_differs`, `obs_first_diff`, `detail`, and `monitor`, the monitor's verdict |
| `waive` | the faults the analysis found to have no effect, with the `reason` |
| `program` | the fault-free run: its length, the cycle limit, the monitor's window |

## The two tables

```
unit          faults  waived    kept      sig     trap     hang abnormal observed   silent
fetch           4708     839    3869      490      771     1504      157       99      848
...
total          51224   13159   38065    19910     3346     5069      590      294     8856
```

`faults` is every fault of the unit, `waived` the ones the analysis showed to
have no effect (see [flow.md](flow.md#faults-without-effect)), `kept` the rest.
The six columns after that add up to `kept`: each fault that is not waived has
exactly one outcome.

```
                  -------- all faults --------        ------ without waived ------
unit               sig   +trap   +hang    +abn         sig   +trap   +hang    +abn
total            38.87   45.40   55.30   56.45       52.31   61.10   74.41   75.96
```

Coverage, in percent. The columns add up from left to right: `+trap` is
signature and trap together, and `+abn` is everything that counts as detected.
It is given over all faults and over the faults that are not waived. The first
needs no analysis and no argument about it, and is the same on both sides when
`make waive` was not run. The second is closer to what the library achieves on
the logic that is there: in this configuration a good part of the RTL's
signals belong to features that are switched off.

## The outcomes

A run ends in one of four ways that count as detected, or it passes.

| column | outcome in the database | decided by |
| --- | --- | --- |
| `sig` | `detected_signature` | the program reported a failure |
| `trap` | `detected_trap` | the program took a trap, and its handler reported it |
| `hang` | `detected_hang` | no result within the cycle limit |
| `abnormal` | `abnormal_end` | the run ended without a result the testbench can read |
| `observed` | `undetected_observed` | the program reported a pass, and the core's outputs differed from the fault-free run in some cycle |
| `silent` | `undetected_silent` | the program reported a pass, and the core's outputs were the same in every cycle |

The mechanisms are kept apart because they do not rest on the same thing.

**sig** is the library's own doing. A test returned something other than
`STL_PASS`: its signature differed, or the flow counter showed that it did not
run as a whole. A test compares once, when it ends, so a fault that shows early
in a long test is reported late. A few runs in this column reported a failure
for another reason: the fault sent the program down the failure path, or `main`
returned without a result and the start-up code reported for it.

**trap** needs a handler that reports the trap, which the start-up code here
has. The traps that `stl_trap`, `stl_irq` and `stl_decode` raise on purpose go
to handlers of their own and are not counted here; any trap that reaches the
start-up code is taken for a failure. Look at the causes before relying on this
column:

```sql
SELECT value AS mcause, COUNT(*) FROM result
WHERE outcome = 'detected_trap' GROUP BY 1 ORDER BY 2 DESC;
```

Causes 1, 5 and 7 are bus errors. They happen because the fault made the core
access an address outside the testbench's RAM and control block. A system with
more of its address space in use answers fewer stray accesses with an error, so
this part of the column depends on the memory map. Cause 2, an illegal
instruction, is decided inside the core.

**hang** needs a watchdog outside the core. The testbench has none: a run is
cut off at `hang_factor` (2 in `stl.toml`) times the length of the fault-free
run. A run that takes longer than normal but ends within the limit is judged
by what it reports.

**abnormal** is a run that ended, but not with a readable result: the status
word the program wrote is none of the known values, or the simulation was
stopped without one. The software that reports the result runs on the core
that has the fault, so the report can be hit as well. It counts as detected on
the assumption that the system takes anything but a correct pass for a failure;
see [assumptions.md](assumptions.md).

## Noticed, and visible

Two questions can be asked of every run, and the database holds the answer to
both:

- Was the fault **noticed**? That is the outcome.
- Was it **visible**: did an output of the core differ from the fault-free run
  in any cycle? That is `obs_differs`, and `obs_first_diff` is the first cycle
  it did. The outputs are the two bus requests with their address, strobes and
  write data, and the status outputs. The comparison is exact to the cycle.

```sql
SELECT outcome, SUM(obs_differs = 1) AS differs, SUM(obs_differs = 0) AS same
FROM result GROUP BY outcome;
```

| | outputs differ | outputs the same |
| --- | ---: | ---: |
| noticed (`sig`, `trap`, `hang`, `abnormal`) | 28,915 | 0 |
| passed | 294 (`observed`) | 22,015 (`silent`) |

A fault that is noticed is always visible, because the report itself goes
through the outputs: writing a failure instead of a pass, entering the trap
handler and running past the end all change what the core does on the bus. That
leaves three kinds of fault, and each says something different about the
library.

### silent: not exercised

The program ran, reported a pass, and nothing outside the core was different.
Either the program never used the logic the fault is in, or it did and the
effect was lost inside the core, or the fault cannot have an effect at all and
the analysis could not show it.

This is where coverage is gained, as long as the logic is there to be used:
add tests, instructions or operands that use it. What is left after that
belongs to features the configuration switches off, to debug mode, and to
outputs nothing is connected to. Start with where the faults are:

```sql
SELECT f.module, COUNT(*) AS silent
FROM result r JOIN fault f ON f.id = r.fault_id
LEFT JOIN waive w ON w.fault_id = f.id
WHERE r.outcome = 'undetected_silent' AND w.fault_id IS NULL
GROUP BY f.module ORDER BY silent DESC;
```

A fault is silent with respect to the program that was run, no more. It says
nothing about whether the fault is harmless in an application.

### observed: exercised, but not checked

The fault changed what the core does on its outputs, and the program still
reported a pass. These are the faults to look at first: the effect is known to
leave the core, and nothing caught it.

```sql
SELECT f.signal, f.bit, f.sa, r.end_cycle, r.obs_first_diff
FROM result r JOIN fault f ON f.id = r.fault_id
WHERE r.outcome = 'undetected_observed' ORDER BY f.signal, f.bit;
```

Compare `end_cycle` with the length of the fault-free run (the first line of
the report):

- **Same length.** A result went wrong, or arrived in another cycle, and was
  not folded into a signature. The fix is in the test: fold in more of what it
  computes. These are cheaper to gain than silent faults, since the logic is
  already exercised. Some cannot be gained by software at all: an alert output
  stuck at 1 is visible to the system, and to no instruction.
- **Another length.** The fault changed the way through the program: a test was
  left out, or the branch to the failure path was not taken, and a pass was
  reported early. Software running on the faulty core cannot rule this out; it
  is what the watchdog in [assumptions.md](assumptions.md) is for.

### noticed: how late?

Coverage does not say when a fault was noticed. `obs_first_diff` does: it is
the first cycle the core put something wrong on its outputs, and `end_cycle` is
when the run ended.

```sql
SELECT outcome,
       SUM(end_cycle - obs_first_diff <= 20)               AS at_the_report,
       SUM(end_cycle - obs_first_diff BETWEEN 21 AND 1000) AS within_1000,
       SUM(end_cycle - obs_first_diff > 1000)              AS later
FROM result
WHERE outcome IN ('detected_signature', 'detected_trap', 'abnormal_end')
GROUP BY outcome;
```

| | at the report | within 1,000 cycles | later |
| --- | ---: | ---: | ---: |
| `sig` | 14,488 | 511 | 4,911 |
| `trap` | 1,312 | 1,017 | 1,017 |
| `abnormal` | 262 | 176 | 152 |

In the first column the only thing that differed was the report: the fault was
caught before it showed anywhere else. In the last, the core had been putting
out something wrong for more than 1,000 cycles. For `sig` that is mostly the
price of comparing a signature once, at the end of a test.

## Judged by a monitor

Everything above is the run as the program judged it. The simulator judges
every run a second time, as a monitor outside the core would that is sent each
test's result: see [flow.md](flow.md#a-second-judge-the-monitor) for its
rules. The report sets the two side by side:

```
Judged by a monitor outside the core
It takes for a pass: every test reported once, in order, with result 0, each
282 to 91098 cycles after the one before, and then the program's pass.
Detected faults, of all faults:
unit          faults   program       %   monitor       %   more
fetch           4708      2922   62.06      2934   62.32    +12
decode          5282      3657   69.24      3692   69.90    +35
...
total          51224     28915   56.45     28980   56.58    +65
```

`program` is the four outcomes that count as detected, added up. `monitor` is
every run the monitor did not pass. The program's pass is one of the things
the monitor asks for, so it detects all the program does, and `more` is never
negative.

```
The 65 faults only the monitor detects passed as the program saw it. The rule they broke:
  count      22   the program reported a pass before every test had reported
  value      33   a test's result was not 0, and the program passed all the same
  early       7   a report sooner than the window allows
  late        3   a report, or the pass, later than the window allows
```

These are the faults that broke the judge along with the judged. They are
among the `observed` ones above: the outputs of the core differed, and the
program reported a pass.

- **count**: the program left its loop after the first test, or before it,
  and reported a pass some 3,080 cycles into a run of 162,066.
- **value**: a result other than 0 was reported, and the program passed all
  the same. Either the comparison of the result went wrong along with the
  test: with one bit of the ALU's operation stuck, all nine tests reported a
  failure and the program still reported a pass. Or no jump was taken any
  more, and the program fell through the calls and the comparisons to the
  place where it reports a pass, some hundred cycles after the start.
- **early**: the reports came in a burst, nine within some two hundred cycles, or
  the first one came too soon.
- **late**: every result was right, and the run took more than half as long
  again.

`result.monitor` has the verdict for every fault:

```sql
SELECT monitor, COUNT(*) FROM result GROUP BY 1 ORDER BY 2 DESC;
```

`nopass` is a run in which no rule was broken and no pass came: the program
reported a trap or nothing at all.

What the second set of figures assumes of the system is in
[assumptions.md](assumptions.md). The window is the part to look at: a monitor
with a wider one than the campaign's catches fewer of the `early` and `late`
faults.

## The rest of the report

```
Detected faults by the test that was running
test             sig     trap     hang abnormal
1               5130     1146      657      149
2                437      149       64        0
3               3920       27       48        0
4               7515      205      113        0
...
other            264     1726     3562      432
```

The program tells the testbench which test it is about to run, and it stops at
the first one that does not pass, so a fault is counted under the first test
that catches it: a test that runs late gets what the ones before it left. The
numbers are those of `STL_ID_<NAME>` in `stl.h`. `other` is a run in which no
test had been announced yet, or in which the fault changed the number on its
way out. Most hangs are there: the core stopped working as soon as the fault
was injected, and no test can take the credit.

```
961 results were read from a status word with one wrong bit: 486 FAIL, 475 TRAP
```

The status values differ from one another in at least 8 bits, and the testbench
takes a word that is one bit away from a value to be that value. This line says
how often that happened. The word as written is in `result.detail`.

```
waived: 11359 CONST0, 127 CONST1, 1673 UNOBSERVABLE
all 13159 waived faults that were simulated passed silently, as the analysis says
```

Waived faults are injected like any other. Each must come out `silent`; one
that does not contradicts the analysis, is listed as an error, and makes the
report exit with a failure.

## An incomplete campaign

A fault can be left without a result: the campaign was interrupted or limited
to some chunks, a simulator did not behave like the fault-free one and was not
used, a run ended in a simulation error, or the fault could not be injected.

Such a fault stays in the denominator and counts as not detected. A campaign
that went wrong in part can then only understate the coverage, never overstate
it. The report says so before the first table, adds a `no result` column, and
exits with a failure:

```
WARNING: 1316 of 51224 faults have no result: 1316 not run.
They count as not detected, so the figures below are a lower bound and not
the coverage of the program.
  simulator c00 was not used: differs from the golden run: ...
```

Run `make sims` and `make campaign` again; only the missing faults are run.

## Looking at one fault

Every fault can be run again by hand. Take the simulator from the `chunk`
column and give it the fault:

```sh
B=../ibex-build
$B/sim/c36/Vstl_tb +vmem=$B/sw/stl/stl.vmem --quiet \
    --obs-ref $B/campaign/stl/golden.obs \
    --inject-signal 'u_core.u_top.gen_regfile_ff.register_file_i.g_plain_rf.g_rf_flops[15].rf_reg_q' \
    --inject-bit 0 --inject-type 0
```

```
STL INJECT cycle=74 signal=... bit=0 sa=0
STL SIG cycle=3072 test=1 value=0xa24fcfec
STL END cycle=3084 result=FAIL test=1 signature=0xa24fcfec obs_hash=... obs=differs obs_first_diff=3072
```

`STL SIG` is what a test returned: 0 for a pass, otherwise what differed. A
value equal to `STL_FLOW_STEP` of the test means it returned a pass without
having run; see [library.md](library.md#the-flow-counter). The disassembly of
the program is next to it, in `$B/sw/stl/stl.dis`.

## What the figures do not say

- They are for RTL signals, not for the gates of a netlist. The gate-level flow
  has figures of its own for the same program, and they are higher; why the
  two differ is in [gate.md](gate.md#what-it-gives-today).
- `trap` depends on the memory map, `hang` and `abnormal` on a watchdog outside
  the core. Only `sig` is the library alone.
- The monitor's figures are those of a model without faults of its own, and
  with the window the campaign gave it.
- A fault counted as detected may have been visible for a long time before; see
  above.
- The analysis that waives faults is conservative, so faults without effect
  remain among the silent ones.
