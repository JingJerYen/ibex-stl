# ibex-stl

A software self-test library (STL) for the
[Ibex](https://github.com/lowRISC/ibex) RISC-V core, with everything that is
needed to measure what it detects. The measuring is done by
[faultgrade](https://github.com/JingJerYen/faultgrade), an open-source tool
that was a part of this repository first: every stuck-at fault is injected in
simulation, one at a time, and the outcome recorded. There are two fault lists,
each with a flow of its own: the signals of the RTL, and the pins of a gate
netlist of the core.

The library has nine tests: register file, ALU, multiplier and divider,
control and status registers, exceptions, interrupts, loads and stores, jumps
and branches, instruction decoder. They were written for the Ibex
configuration `small` (RV32IMC, no PMP, no instruction cache), and run on
[four others](#other-configurations-of-the-core) as well. Those have a tenth,
for the 16-bit instructions of Zcb and Zcmp.

Stuck-at faults the library detects in `small`:

| fault list | faults | detected | without the faults shown to have no effect |
| --- | --- | --- | --- |
| pins of the gate netlist | 113,240 | 89.78 % | 94.17 % |
| signals of the RTL | 51,224 | 56.45 % | 75.96 % |

The netlist is one of generic gates, made with Yosys; there is no cell library
behind it. [doc/gate.md](doc/gate.md#what-it-gives-today) says why the two
differ, and [doc/assumptions.md](doc/assumptions.md) what the figures ask of
the system, a watchdog outside the core among it. Neither the library nor the
figures have been assessed or certified by anybody.

The [releases](https://github.com/JingJerYen/ibex-stl/releases) have the
library as source and as an archive, with the reports of the campaigns that
were run with it.

## What is here

| | |
| --- | --- |
| `stl/` | the library, and all a system needs of this repository: one function per test, in assembly |
| `sw/stl/` | the program that runs the library on the testbench |
| `sw/stl_check/` | checks of the library: every test leaves the caller's registers and memory alone, and passes wherever it is linked |
| `sw/common/`, `sw/smoke/` | start-up code and a small program for trying the testbench |
| `tb/` | the testbench: one Ibex core, a RAM, a control block |
| `faultgrade/` | the tool that runs the fault campaigns, a git submodule |
| `faultgrade.toml`, `rtl.f` | its configuration for Ibex, and the Ibex sources it reads |
| `scripts/` | what the Makefile calls: expected signatures, the check of the tools, the release |
| `docker/` | an image with the tools |
| `doc/` | the documentation |
| `extra/` | not used by anything above: a result monitor for a system, a block outside the core that judges the tests' results, and its unit test |

## Using the library

Take the directory `stl/`; no source file in it includes one outside it. A
RISC-V GCC is enough to build it, with the command in
[stl/README.md](stl/README.md). Or take what `make lib` builds from it,
`libstl.a` and its headers: that has the configuration built in, so another
system needs an archive of its own.

`stl/include/stl.h` is the interface. Every test is a function that takes no
arguments and returns `STL_PASS` (0) or something else. The tests are
independent of one another.

```c
#include "stl.h"

if (stl_run(stl_regfile, STL_FLOW_STEP(STL_ID_REGFILE)) != STL_PASS) {
  /* the core is faulty */
}
```

What the system has to provide:

- **A caller in machine mode, with interrupts off**, and not in a trap handler.
- **A watchdog outside the core, and a handler for unexpected traps.** A
  faulty core may hang or trap instead of returning a result.
- **A bus error and interrupts**, for two of the tests: `stl_trap` needs an
  address that answers with a bus error, `stl_irq` a way to raise interrupts.
  `stl_config.h` in `stl/config/<configuration>/` names both, for the testbench
  here.
  After changing it, or a test, `make expected` writes the expected signatures
  again; that needs the simulator (`make sim`).
- **A place for two sections** in the linker script: `.stl_data`, the 200 bytes
  of RAM the tests write to (368 with Zcb or Zcmp), and `.stl_far`, 184 bytes
  of code and constants that should be far from the rest of the library. See
  [doc/library.md](doc/library.md#memory).

The whole list is in [doc/assumptions.md](doc/assumptions.md).

## Running the flow: what you need

- The [Ibex](https://github.com/lowRISC/ibex) sources, by default in `../ibex`.
  The figures here are for commit `743aa1ac58a2`.
- [Verilator](https://verilator.org) 5.052 or later
- A RISC-V GCC that can build `rv32imc` (`riscv64-unknown-elf-gcc` by default)
- Python 3.11 or later with [pyslang](https://pypi.org/project/pyslang/) and
  [PyYAML](https://pypi.org/project/PyYAML/)
- For the fault analysis (`make waive`) and the gate-level flow (`make
  gate-*`): [Yosys](https://github.com/YosysHQ/yosys) with the
  [slang frontend](https://github.com/povik/yosys-slang), and the SAT solver
  `yices-sat`. All come with the
  [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).
- For the FMEDA workbook (`make fmeda`, and `make release`, which packs it)
  only: the Python package [openpyxl](https://pypi.org/project/openpyxl/)

```sh
git clone --recurse-submodules https://github.com/JingJerYen/ibex-stl.git
git clone https://github.com/lowRISC/ibex.git
git -C ibex checkout 743aa1ac58a2
cd ibex-stl
```

In a clone without `--recurse-submodules`, `git submodule update --init` gets
faultgrade. The library can be built and used without it.

Everything that is built goes to `../ibex-build`. Set `IBEX_ROOT` and `BUILD`
to use other places; `VERILATOR`, `CROSS`, `PYTHON`, `YOSYS` and `SAT_SOLVER`
name the tools. They can be given to `make`, be in the environment, or be
written down once in a file `local.mk`, which git ignores:

```sh
cp local.mk.example local.mk    # then uncomment what is different on your machine
make check-tools                # what is found, and whether it will do
```

`make check-tools` also compares the versions with those the figures in `doc/`
were made with. With another Ibex, compiler or Yosys the flow works as well,
but the program or the netlist may differ, and the coverage a little with them.

### With Docker

[docker/Dockerfile](docker/Dockerfile) has all the tools, in those versions.
It is for x86-64, downloads about 1.5 GB and makes an image of 1.2 GB.

```sh
docker build -t ibex-stl docker/
mkdir -p ../ibex-build
docker run --rm -u "$(id -u):$(id -g)" \
    -v "$PWD:/work/ibex-stl" -v "$PWD/../ibex:/work/ibex:ro" \
    -v "$PWD/../ibex-build:/work/ibex-build" ibex-stl make check-tools
```

Put any other `make` command in the place of the last one. This repository,
the Ibex sources and the build directory stay on the host; the container has
paths of its own, which win over those in `local.mk`. With rootless Podman,
leave out `-u`.

## Running the flow: the commands

The fault-free simulator and a program:

```sh
make sim              # the simulator, in ../ibex-build/sim/golden
make sw PROG=smoke    # a program, in ../ibex-build/sw/smoke
../ibex-build/sim/golden/Vfaultgrade +program=../ibex-build/sw/smoke/smoke.vmem
```

The library on the fault-free core:

```sh
make golden           # build the library, run it and check it; needs `make sim`
make lib              # the library as an archive with its headers, in ../ibex-build/lib
```

`make golden` runs the library with different bus timings, in two layouts and
linked from the archive, and then `sw/stl_check`. Every run has to pass.

A fault campaign on the RTL:

```sh
make faults     # list the fault sites and cut them into chunks
make waive      # find the faults that cannot have any effect (optional, needs Yosys)
make sims       # build the simulators: one fault-free, one per chunk
make golden     # build the library and run it on the fault-free core
make campaign   # inject every fault
make report     # coverage by unit
```

`make campaign` can be interrupted; run it again and it continues. `make waive`
can be run at any point; the report takes it in when it is there. After `make
faults`, run `make waive` again.

The same campaign on a gate netlist, with its results under
`../ibex-build/gate`:

```sh
make gate-netlist    # synthesise the core to gates
make gate-faults     # list every pin of every cell and cut the list into chunks
make gate-sims       # build the simulators: one of the netlist as it is, one per chunk
make sim golden      # the RTL simulator and the library, if they are not built yet
make gate-campaign   # inject every fault; about 25 minutes on 48 cores
make gate-report     # coverage by unit, and by instance of the RTL hierarchy
make fmeda           # a workbook to support a failure-mode analysis
```

### Other configurations of the core

`CONFIG` picks the configuration of the core, by its name in Ibex's
`ibex_configs.yaml`. It goes with every command:

```sh
make CONFIG=maxperf sim golden
make CONFIG=maxperf faults waive sims campaign report
```

The default is `small`. What is built for another configuration goes to a
directory of its name in the build directory, here `../ibex-build/maxperf`, so
the configurations do not get in each other's way.

| `CONFIG` | what it adds | has no test yet | RTL faults | detected | without those of no effect |
| --- | --- | --- | --- | --- | --- |
| `small` | | | 51,224 | 56.45 % | 75.96 % |
| `maxperf` | write-back stage, branch target ALU, single-cycle multiplier, Zcb, Zcmp | | 52,208 | 58.58 % | 77.61 % |
| `maxperf-pmp` | the same, and a PMP with 16 entries | PMP | 64,426 | 48.01 % | 59.39 % |
| `maxperf-pmp-bmbalanced` | the same, and bit manipulation | PMP, bit manipulation | | not measured | |
| `maxperf-pmp-bmfull` | the same, and more of it | PMP, bit manipulation | | not measured | |

At gate level there is a complete campaign for `small` and for `maxperf`, where
127,565 of 140,688 faults are detected: 90.67 %, and 93.78 % without those of no
effect. Zcb and Zcmp show there and hardly on the RTL: their instructions are
decoded inside `case` statements, where the RTL has no signals to inject a
fault into.

All tests pass on a fault-free core of each configuration. The library has not
been adapted to the other names in `ibex_configs.yaml`.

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

## Documentation

- [doc/library.md](doc/library.md): how a test decides, the expected
  signatures, the flow counter, what each test does, adding a test
- [doc/flow.md](doc/flow.md): the testbench, the programs, and what the
  campaigns need to know about Ibex
- [doc/gate.md](doc/gate.md): the library on a gate netlist of the core, and
  what it detects there
- [doc/monitor.md](doc/monitor.md): the result monitor block, its protocol and
  its registers
- [doc/assumptions.md](doc/assumptions.md): what the library and the coverage
  figures assume about the system, and the limits of the flow

and in faultgrade:

- [flow.md](https://github.com/JingJerYen/faultgrade/blob/main/doc/flow.md) and
  [gate.md](https://github.com/JingJerYen/faultgrade/blob/main/doc/gate.md):
  how the two flows work, and how faults without effect are found
- [report.md](https://github.com/JingJerYen/faultgrade/blob/main/doc/report.md):
  reading the report, what each outcome says, with this library as the example
- [fmeda.md](https://github.com/JingJerYen/faultgrade/blob/main/doc/fmeda.md):
  the FMEDA workbook: what it calculates, and what its numbers can carry

## License

Apache License 2.0, see [LICENSE](LICENSE).
