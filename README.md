# ibex-stl

A software self-test library (STL) for the [Ibex](https://github.com/lowRISC/ibex)
RISC-V core, together with an open-source flow that measures what the library
detects: every stuck-at fault is injected in simulation, one at a time, and
the outcome recorded. There are two fault lists, each with a flow of its own:
the signals of the RTL, and the pins of a gate netlist of the core.

**Status: early.** The flow runs end to end; the library has nine tests
(register file, ALU, multiplier and divider, control and status registers,
exceptions, interrupts, loads and stores, jumps and branches). The gate
netlist is one of generic gates, made with Yosys; there is no cell library
behind it.

## What is here

| | |
| --- | --- |
| `stl/` | the library, and all a system needs of this repository: one function per test, in assembly |
| `sw/stl/` | the program that runs the library on the testbench |
| `sw/stl_check/` | checks of the library: every test leaves the caller's registers and memory alone, and passes wherever it is linked |
| `sw/common/`, `sw/smoke/` | start-up code and a small program for trying the testbench |
| `tb/` | the testbench: one Ibex core (`small` configuration), a RAM, a control block |
| `flow/stlflow/` | the fault-injection flow, at RTL level |
| `flow/stlflow/gate/` | the same at gate level |
| `stl.toml` | its configuration |
| `docker/` | an image with the tools |
| `doc/` | the documentation |
| `extra/` | not used by anything above: a result monitor for a system, a block outside the core that judges the tests' results, and its unit test |

## What you need

- The Ibex sources (by default in `../ibex`)
- [Verilator](https://verilator.org) 5.052 or later
- A RISC-V GCC that can build `rv32imc` (`riscv64-unknown-elf-gcc` by default)
- Python 3.11 or later with [pyslang](https://pypi.org/project/pyslang/)
- For the fault analysis (`make waive`) and the gate netlist
  (`make gate-netlist`): [Yosys](https://github.com/YosysHQ/yosys) with the
  [slang frontend](https://github.com/povik/yosys-slang), and for the
  analysis the SAT solver `yices-sat`. All come with the
  [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).
- For the FMEDA workbook (`make fmeda`, and `make release`, which packs it)
  only: the Python package [openpyxl](https://pypi.org/project/openpyxl/)

Everything that is built goes to `../ibex-build`. Set `IBEX_ROOT` and `BUILD`
to use other places; `VERILATOR`, `CROSS`, `PYTHON` and `YOSYS` name the tools.
They can be given to `make`, be in the environment, or be written down once in
a file `local.mk`, which git ignores:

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

## Building and running

The fault-free simulator and a program:

```sh
make sim              # the simulator, in ../ibex-build/sim/golden
make sw PROG=smoke    # a program, in ../ibex-build/sw/smoke
../ibex-build/sim/golden/Vstl_tb +vmem=../ibex-build/sw/smoke/smoke.vmem
```

The library on the fault-free core:

```sh
make golden           # builds the library with sw/stl and runs it, in two layouts and as an archive, then checks it with sw/stl_check
make lib              # the library as an archive with its headers, in ../ibex-build/lib
```

A fault campaign:

```sh
make faults     # list the fault sites and cut them into chunks
make waive      # find the faults that cannot have any effect
make sims       # build the simulators: one fault-free, one per chunk
make golden     # build the library and run it on the fault-free core
make campaign   # inject every fault
make report     # coverage by unit
```

`make campaign` can be interrupted; run it again and it continues. `make waive`
is optional and can be run at any point; the report takes it in when it is
there. After `make faults`, run `make waive` again.

The same campaign on a gate netlist, with its results under
`../ibex-build/gate`:

```sh
make gate-netlist    # synthesise the core to gates
make gate-faults     # list every pin of every cell and cut the list into chunks
make gate-sims       # build the simulators: one of the netlist as it is, one per chunk
make golden          # build the library, if it is not built yet
make gate-campaign   # inject every fault
make gate-report     # coverage by unit, and by instance of the RTL hierarchy
make fmeda           # a workbook to support a failure-mode analysis
```

## Using the library

Take the directory `stl/`; no source file in it includes one outside it. Or
take what `make lib` builds from it, `libstl.a` and its headers: that has the
configuration built in, so another system needs an archive of its own.

`stl/include/stl.h` is the interface. Every test is a function that takes no
arguments and returns `STL_PASS` (0) or something else. The tests are
independent of one another.

```c
#include "stl.h"

if (stl_run(stl_regfile, STL_FLOW_STEP(STL_ID_REGFILE)) != STL_PASS) {
  /* the core is faulty */
}
```

Two of the tests need something from the system: `stl_trap` an address that
answers with a bus error, `stl_irq` a way to raise interrupts. `stl_config.h`
in `stl/config/small/` names both, for the testbench here. After changing it, or a test,
`make expected` writes the expected signatures again.

The linker script of the system places two sections: `.stl_data`, the 200
bytes of RAM the tests write to, and `.stl_far`, 184 bytes of code and
constants that should be far from the rest of the library. See
[doc/library.md](doc/library.md#memory).

## Making a release

```sh
make release VERSION=v0.1.0    # ../ibex-build/release/ibex-stl-v0.1.0.tar.gz
```

The package has the library as source and as an archive, the coverage reports
of both campaigns with one row per fault, the [FMEDA workbook](doc/fmeda.md)
with its inputs empty, the documentation, and `VERSIONS.txt`, which says what
they were made with. It is refused if something is not committed, or if a
campaign was run with another program than this commit builds.
`CAMPAIGNS=<directory>` names the build directory with the campaigns, if it is
another one.

## Documentation

- [doc/library.md](doc/library.md): how a test decides, the expected
  signatures, the flow counter, what each test does, adding a test
- [doc/flow.md](doc/flow.md): the testbench, the fault list, the simulators,
  a campaign, faults without effect
- [doc/gate.md](doc/gate.md): the gate-level flow: the netlist, pins as fault
  sites, coverage by instance
- [doc/fmeda.md](doc/fmeda.md): the FMEDA workbook: what it calculates, and
  what its numbers can carry
- [doc/report.md](doc/report.md): reading the report, what each outcome says
  about the library, looking at single faults
- [doc/monitor.md](doc/monitor.md): the result monitor block, its protocol and
  its registers
- [doc/assumptions.md](doc/assumptions.md): what the library and the coverage
  figures assume about the system, and the limits of the flow

## License

Apache License 2.0, see [LICENSE](LICENSE).
