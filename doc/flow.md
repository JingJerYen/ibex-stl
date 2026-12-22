# Measuring the library on Ibex

**English** | [繁體中文](zh-TW/flow.md)

The campaigns are run by
[faultgrade](https://github.com/JingJerYen/faultgrade), which is a submodule of
this repository. Its documentation says how a fault is listed, injected and
judged:
[the RTL flow](https://github.com/JingJerYen/faultgrade/blob/main/doc/flow.md),
[the gate-level flow](https://github.com/JingJerYen/faultgrade/blob/main/doc/gate.md),
[reading the report](https://github.com/JingJerYen/faultgrade/blob/main/doc/report.md).
This page is about what is particular to Ibex: the testbench, the programs, and
what the analysis of faults without effect finds in this core. The figures at
gate level are in [gate.md](gate.md).

```sh
make rtl                # every step of the RTL flow, and the coverage
make report             # the full report
make gate               # every step of the gate-level flow, and the FMEDA workbook
make fg CMD="..."       # any other command of faultgrade
```

`make rtl` and `make gate` build the library's test program, `sw/stl`, and
hand it to `faultgrade rtl` and `faultgrade gate`, which do each step only if
its result is not current. Everything goes to the build directory, with what
was on the screen in `faultgrade.log`. `faultgrade.toml` is the project's
configuration; the Makefile adds what it cannot know: the configuration of the
core as macros, the build directory, `IBEX_ROOT`, the program, the names of the
library's parts for the reports, and the tools of `local.mk`. `FLAGS` hands
options on to `rtl`, `gate` and `report`, and `fg` takes a whole command:

```sh
make rtl FLAGS="-j 48"                                  # 48 simulations at once
make report FLAGS="--csv faults.csv"                    # one row per fault as well
make fg CMD="rtl campaign --group c36 --limit 100"      # a quick look at one group
make fg CMD="gate report"
make fg CMD=status                                      # how far each flow has got
```

## The testbench

`tb/stl_core.sv` is the core alone: one `ibex_top`, with the inputs that are
taken to be static tied off. Both the simulators and the analysis read this
file, so what it fixes is the same for both.

Its parameters are those of a configuration in Ibex's `ibex_configs.yaml`:
`make CONFIG=<name>`, by default `small`. The Makefile reads the configuration
with Ibex's own script, `util/ibex_config.py`, and passes every field of it as a
macro `IBEX_CFG_<field>`. What is built for a configuration
other than `small` is in a directory of its name in the build directory.

`tb/stl_tb.sv` puts a memory and a control block around it:

| address | |
| --- | --- |
| `0x0002_0000` - `0x0002_0fff` | control block |
| `0x0010_0000` - `0x001f_ffff` | RAM, 1 MiB, loaded from the `+program=` file |
| anywhere else | bus error |

A request is granted in the cycle it is made and answered in the next one.
With `+bus_wait=<seed>` the grant is held back in a part of the cycles,
differently for each seed; `make golden` uses this to check that no signature
depends on timing. The interrupts are driven by the program itself, through
the control block. The debug request is not an input of the testbench's core:
`tb/stl_core.sv` ties it to 0.

The reset starts high and then falls. Ibex gates its own clock while it is in
reset, so a flop with an asynchronous reset is only reset by that edge.

A write to the control block becomes a
[report to the simulator](https://github.com/JingJerYen/faultgrade/blob/main/doc/testbench.md#the-reports).

### The control block

The program reports through it. The registers and values are defined in
`sw/common/stl_regs.h`.

| offset | register | a write |
| --- | --- | --- |
| `0x00` | `CHAR_OUT` | prints the low byte |
| `0x08` | `SIM_CTRL` | bit 0 stops the simulation |
| `0x10` | `SIGNATURE` | sets the program's result word |
| `0x14` | `STATUS` | see below |
| `0x18` | `TEST_ID` | names the part of a test the next result belongs to |
| `0x1c` | `TEST_SIG` | logs what that part returned |
| `0x20` | `IRQ` | drives the core's interrupt inputs from the next cycle on |
| `0x24` | `IRQ_LATER` | the same, 64 cycles after the write |
| `0x28` | `GUARD_LO` | first address of the range the write guard allows |
| `0x2c` | `GUARD_HI` | the address after its last; 0 switches the guard off |

A bit of `IRQ` is the interrupt that has that bit in `mip`: 3 software, 7
timer, 11 external, 16 to 30 the fast ones, and 31 for the non-maskable
interrupt. The input is high for as long as the bit is set.

While `GUARD_HI` is not 0, every write to the RAM outside the range is
reported with a line `STL GUARD test=... addr=...`; the write is done
and the run goes on. `sw/stl_check` uses it to find a test that writes to
memory that is not its own. Only the first eight are printed.

| `STATUS` value | means |
| --- | --- |
| `"INJT"` | the fault may be injected from here on |
| `"PASS"` | passed; ends the run |
| `"FAIL"` | failed; ends the run |
| `"TRAP"` | unexpected trap, `SIGNATURE` holds `mcause`; ends the run |

The values are those of faultgrade, ASCII words that a single stuck bit does not
turn into one another.

### The outputs of the core

`obs_o` of the testbench has the outputs of `stl_core`: the two bus requests,
with address, strobes and write data while they are valid, and the status
outputs (sleep, alerts, double fault). They are compared with the fault-free
run in every cycle, as a lockstep core would do, which tells whether a fault
reached the boundary of the core, whatever the program concluded.

### Looking at a run

```sh
../ibex-build/sim/golden/Vfaultgrade +program=../ibex-build/sw/stl/stl.vmem
```

`FG TEST` is what a part of a test returned: 0 for a pass, otherwise what
differed. `test` is its number: 1027 is `0x403`, part 3 of test 4, `stl_csr_3`. A
value equal to `STL_FLOW_STEP` of the number means it returned a pass without
having run; see [library.md](library.md#the-flow-counter). When the run ends
with a trap, `value` is `mcause`. The disassembly of a program is next to it, in
`sw/stl/stl.dis`.

## The fault list and the simulators

Every net and variable below `u_core.u_top` is a fault site, except the lint
sinks `unused_*`: 25,612 bits in `small`, and two faults for each. They are
spread over 38 simulators.

## Faults without effect

The waive analysis (`make fg CMD="rtl waive"`, and a step of `make rtl` when
Yosys is there) takes `tb/stl_core.sv` for the whole world the core lives in. In
`small` it finds 13,159 of the 51,224 faults to have no effect, many of them in
the logic of features this configuration switches off.

The solver adds what takes several bits together to see. For this core it finds
that `debug_mode_q` stays 0, that `dcsr`, `depc` and the two `dscratch`
registers keep their reset values, that the controller is never in a debug
state, and from those the nets that only matter in debug mode: the write enables
of the debug registers, the request to enter debug mode. All of it follows from
the debug request being tied to 0.

What it leaves in the list: a bit of `depc` stuck at the value it does not have
is a difference in `depc`, and the analysis does not see that no instruction
can read it outside debug mode.

It runs for about a minute and a half. With the single-cycle multiplier of the
`maxperf` configurations it is six to eight minutes.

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

`sw/smoke/` is a small C program for trying the testbench; `sw/stl/` runs the
library, which is in `stl/`; `sw/stl_check/` checks that the library's tests
leave the caller's registers and memory alone, and `sw/stl_interrupts/` that
interrupts can be on between two parts of them (see
[library.md](library.md#the-check-of-the-library)). A program named in
`STL_USERS` in the Makefile is linked with the library.

## Making a release

```sh
make release VERSION=v0.1.0    # ../ibex-build/release/ibex-stl-v0.1.0.tar.gz
```

The package has the library as source and as an archive, the coverage reports
of both campaigns with one row per fault, the
[FMEDA workbook](https://github.com/JingJerYen/faultgrade/blob/main/doc/fmeda.md)
with its inputs empty, the documentation, and `VERSIONS.txt`, which says what
they were made with. It is refused if something is not committed, or if a
campaign was run with another program than this commit builds.
`CAMPAIGNS=<directory>` names the build directory with the campaigns, if it is
another one. With `CONFIG` the package is for that configuration, and has its
name.
