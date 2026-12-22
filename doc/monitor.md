# The result monitor

**English** | [繁體中文](zh-TW/monitor.md)

`extra/stl_monitor.sv` is a small block that judges the tests of the library from
outside the core. The core runs the tests and reports each result to it; the
monitor, not the core, decides whether the run passed.

The fault campaign does not use this block. It judges every run a second time
with a model that needs no registers: see [In a campaign](#in-a-campaign).

## Why

The tests run on the core they test, and so does the code that judges them. A
fault that breaks a test can break that code as well: a comparison that ends in
a branch is no use when branches do not work. A test can find the fault and
return a non-zero result, and the caller still report a pass.

Systems deal with this by handing the result to something the core's faults
cannot reach. A question-and-answer watchdog, as found in safety power-management
chips, is the usual example: the core must answer correctly, in a time window,
in sequence, and a result that is not right gives an answer that is not right.
The monitor does the part of that which matters here: it checks every result,
the order of the tests and the timing.

## Two ways to use the library

| | self-checked | monitored |
| --- | --- | --- |
| who judges | the program, on the core | the monitor |
| the program | runs the tests, compares each result, stops at the first failure | runs the tests, reports every result to the monitor |
| the outcome of a run | the status the program writes | the monitor's alarm |
| stands for a system with | a timing watchdog only | a watchdog or monitor that checks values |

Both use the same tests. The difference between their coverage is what a core
that judges itself loses;
[the report](https://github.com/JingJerYen/faultgrade/blob/main/doc/report.md#judged-by-a-monitor)
has both figures.

## The protocol

```
CMD   <- KeyStart
for every part of every test, in the order the monitor was built with:
  ID    <- the number of the part, STL_PART(TEST, n)
  VALUE <- its result: 0 if it passed
  INV   <- ~result
CMD   <- KeyDone
```

"Test" on this page and in the source means such a part: it is the unit that
returns a result.

The result is the one the library's parts return: their signature XORed with
the expected one, with the flow counter's check ORed in (`stl_run()`), so 0
means passed.

Sending the inverse as well protects the report on its way. A data bit stuck
at 0 cannot make a non-zero result read as 0 without breaking the inverse,
which must then read all ones; a bit stuck at 1 makes the 0 non-zero.

The flow counter is still needed. The monitor sees only what is written. If the
call of a test is skipped, the register that holds the result may still hold
the 0 of the test before, and the monitor cannot tell; the flow counter can.

### Registers

Offsets in bytes. The handshake is that of the Ibex data bus: a request is
granted at once and answered in the next cycle. Writes must be whole, aligned
words.

| offset | name | | |
| --- | --- | --- | --- |
| `0x00` | `CMD` | W | a command key |
| `0x04` | `ID` | W | number of the test being reported |
| `0x08` | `VALUE` | W | its result |
| `0x0c` | `INV` | W | the inverse of its result; completes the report |
| `0x10` | `STATUS` | R | `[0]` alarm, `[1]` done, `[3:2]` state, `[4]` diagnostic passed |
| `0x14` | `CAUSE` | R | first cause of the alarm, 0 if none |
| `0x18` | `FAIL_ID` | R | the ID reported when the alarm was raised |
| `0x1c` | `FAIL_VALUE` | R | the value that broke the rule |
| `0x20` | `COUNT` | R | reports accepted in this run |

### Command keys

| key | value | |
| --- | --- | --- |
| `KeyStart` | `0x3a5c96e1` | start a run |
| `KeyDone` | `0xc5a3691e` | end a run; every test must have been reported |
| `KeyDiag` | `0x6e19a53c` | enter diagnostic mode |
| `KeyDiagEnd` | `0x91e65ac3` | leave it; clears the alarm only if it was raised |

Any two keys differ in at least 16 bits and each has 16 bits set, so a few
wrong bits cannot turn one key into another, and neither all zeros nor all
ones is a key. Any other value written to `CMD` raises the alarm.

### When the alarm is raised

| cause | | |
| --- | --- | --- |
| 1 | `BadCmd` | `CMD` written with a value that is not a key |
| 2 | `Protocol` | a register written out of turn: a report before `KeyStart` or after `KeyDone`, `VALUE` before `ID`, a second `KeyStart`, ... |
| 3 | `BadWrite` | not all four bytes written |
| 4 | `BadAddr` | a write to a register that cannot be written, or not aligned |
| 5 | `NonZero` | a test reported a failure |
| 6 | `NotInverted` | `INV` is not the inverse of `VALUE` |
| 7 | `WrongId` | a test out of order, missing, repeated, or one too many |
| 8 | `TooEarly` | a report completed sooner than `MinCycles` after the previous event |
| 9 | `Timeout` | no event for `TimeoutCycles`: no start, no report, no end |
| 10 | `Count` | `KeyDone` before every test was reported |
| 11 | `DiagMissed` | `KeyDiagEnd` with no alarm to clear |

Events are reset, a command that changes the state, and an accepted report.
The timer stops once a run is done.

The alarm stays until reset; only diagnostic mode, below, clears it. The first
cause is kept, with the test ID and value that went with it.

### Outputs

| output | |
| --- | --- |
| `alarm_o[1:0]` | `2'b01` while all is well, `2'b10` once the alarm is raised. Take anything but `2'b01` as an alarm, so one wire stuck at either value cannot hide it. |
| `done_o` | every test reported in order, `KeyDone` accepted, no alarm |
| `diag_o` | in diagnostic mode |

### Parameters

| parameter | |
| --- | --- |
| `NumTests`, `TestIds` | the tests a run must report, in order; `TestIds[0]` first |
| `MinCycles` | a report sooner than this after the previous event raises the alarm; 0 for no bound |
| `TimeoutCycles` | cycles without an event before the alarm is raised |

The list of tests is a parameter, not a register: the core under test must
not be the one to tell the monitor what to expect. `make monitor-ids` prints
`NumTests` and `TestIds` for the library in a configuration, in the order of
`STL_PARTS` in `stl_config.h`, and between which bounds the time from one report
to the next lies on the testbench. In a system the time the application takes
between two parts comes on top.

### Diagnostic mode

Before relying on the monitor, software can check that its alarm works:

```
CMD <- KeyDiag
ID, VALUE, INV <- a report with a non-zero VALUE     (the alarm must rise)
CMD <- KeyDiagEnd                                    (clears it; DiagMissed if it did not rise)
```

Afterwards `STATUS[4]` is set and a run can start. In diagnostic mode reports
are checked for their value only, not for the order of the tests.

## Faults in the monitor itself

No block can show by itself that it is sound, the monitor no more than the
core. Its faults are in no fault list: the figures for a run judged by a
monitor take the monitor to be independent of the core and working. This is an
assumption of use. Systems usually make it hold in these ways:

- **Independence**: another chip, clock or supply than the core's, so that
  one cause does not take out both.
- **Failing towards an alarm**: the complementary alarm output above; a stuck
  wire reads as an alarm.
- **Forced failures**: a deliberate bad report at start-up, or at a fixed
  interval, to see that the alarm and the reaction to it still work. That is
  what diagnostic mode is for.
- **Its own self-test and pinging of the alarm path**: not in this block.

In ISO 26262 terms its faults are latent: they do no harm until the core fails
as well. The integrator accounts for them in the system's FMEDA; the
[workbook](https://github.com/JingJerYen/faultgrade/blob/main/doc/fmeda.md)
has rows for them on the sheet Other hardware.

## Not in this version

- A challenge (the monitor asking a question the answer must depend on). It
  guards against replaying old answers; with one stuck-at fault at a time, the
  test IDs and their order do the same here.
- Pinging or a heartbeat on the alarm path.
- Redundancy or error codes inside the monitor.
- A clock of its own, or an interface such as SPI.

## Unit test

```sh
make -C extra
```

`extra/stl_monitor_tb.sv` runs one case per rule, each from reset, and
ends with `PASS` or `FAIL`. It is built with `-Wall`. Output goes to
`$BUILD/monitor_test`.

## In a campaign

The testbench has no instance of this block. A campaign answers the question
the block is for, what a core that judges itself loses, with a model in
the simulator that watches the reports the program already makes to the
testbench's control block: each test's number and result, and the final
status. It checks what this block checks of a run: that every test reports,
in order, with a pass, and in time. The documentation of faultgrade has
[the rules](https://github.com/JingJerYen/faultgrade/blob/main/doc/testbench.md#the-monitor) and
[the figures](https://github.com/JingJerYen/faultgrade/blob/main/doc/report.md#judged-by-a-monitor).

The same program is then judged both ways in one run, so the two sets of
figures differ by the judge and by nothing else.

What the model leaves out is what makes this block fit for a system rather
than a testbench: registers of its own, the command keys, the inverse of
every value, diagnostic mode, the alarm on two wires. An earlier integration
had this block on the testbench's bus with a program written to its protocol.
Over the 51,224 faults of the campaign it caught every fault the model
catches and one more, a fault that happened to disturb the computation of the
inverse. It needed a second program and a second campaign for that, and two
programs differ in where their code lies, which moved two other faults the
other way.

## Related designs

- Question-and-answer watchdogs in safety power-management chips, for example
  TI TPS65381-Q1 ([SLVA528D](https://ti.com/document-viewer/lit/html/SLVA528D/GUID-4DB6C92A-6916-4A1E-8309-841CE4C6548D)).
- Fault collection and control units in safety microcontrollers, for example
  ST's FCCU ([AN6042](https://www.st.com/resource/en/application_note/an6042-sr5-e1-line--fccu-fault-sources-and-reaction-stmicroelectronics.pdf)).
- AUTOSAR's watchdog manager: alive, deadline and logical supervision of
  checkpoints ([SWS WatchdogManager](https://www.autosar.org/fileadmin/standards/R23-11/CP/AUTOSAR_CP_SWS_WatchdogManager.pdf)).
- OpenTitan's alert handler: differential alert signals and pinging of the
  alert paths ([theory of operation](https://opentitan.org/book/hw/top_earlgrey/ip_autogen/alert_handler/doc/theory_of_operation.html)).
