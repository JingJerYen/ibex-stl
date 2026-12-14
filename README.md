# ibex-stl

A software self-test library (STL) for the [Ibex](https://github.com/lowRISC/ibex)
RISC-V core, together with an open-source flow that measures what the library
detects: every stuck-at fault in the RTL is injected in simulation, one at a
time, and the outcome recorded.

**Status: early.** The flow runs end to end; the library has eight tests
(register file, ALU, multiplier and divider, control and status registers,
exceptions, interrupts, loads and stores, jumps and branches). Faults are
injected at RTL level only.

## What is here

| | |
| --- | --- |
| `sw/stl/` | the library: one function per test, in assembly |
| `sw/stl_check/` | a check of the library: every test leaves the caller's registers and memory alone |
| `sw/common/`, `sw/smoke/` | start-up code and a small program for trying the testbench |
| `rtl/stl_monitor.sv` | a result monitor for a system: a block outside the core that judges the tests' results |
| `tb/` | the testbench: one Ibex core (`small` configuration), a RAM, a control block |
| `flow/stlflow/` | the fault-injection flow |
| `stl.toml` | its configuration |
| `doc/` | the documentation |

## What you need

- The Ibex sources (by default in `../ibex`)
- [Verilator](https://verilator.org) 5.052 or later
- A RISC-V GCC that can build `rv32imc` (`riscv64-unknown-elf-gcc` by default)
- Python 3.11 or later with [pyslang](https://pypi.org/project/pyslang/)
- For the fault analysis (`make waive`): [Yosys](https://github.com/YosysHQ/yosys)
  with the [slang frontend](https://github.com/povik/yosys-slang). Both come
  with the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).

Everything that is built goes to `../ibex-build`. Set `IBEX_ROOT` and `BUILD`
to use other places; `VERILATOR`, `CROSS`, `PYTHON` and `YOSYS` name the tools.

## Building and running

The fault-free simulator and a program:

```sh
make sim              # the simulator, in ../ibex-build/sim/golden
make sw PROG=smoke    # a program, in ../ibex-build/sw/smoke
../ibex-build/sim/golden/Vstl_tb +vmem=../ibex-build/sw/smoke/smoke.vmem
```

The library on the fault-free core:

```sh
make golden           # builds sw/stl and runs it, then checks it with sw/stl_check; both have to pass
```

A fault campaign:

```sh
make faults     # list the fault sites and cut them into chunks
make waive      # find the faults that cannot have any effect (YOSYS=<path to yosys>)
make sims       # build the simulators: one fault-free, one per chunk
make golden     # build the library and run it on the fault-free core
make campaign   # inject every fault
make report     # coverage by unit
```

`make campaign` can be interrupted; run it again and it continues. `make waive`
is optional and can be run at any point; the report takes it in when it is
there. After `make faults`, run `make waive` again.

## Using the library

`sw/stl/stl.h` is the interface. Every test is a function that takes no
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
names both, for the testbench here. After changing it, or a test,
`make expected` writes the expected signatures again.

The linker script of the system places two sections: `.stl_data`, the 172
bytes of RAM the tests write to, and `.stl_far`, 184 bytes of code and
constants that should be far from the rest of the library. See
[doc/library.md](doc/library.md#memory).

## Documentation

- [doc/library.md](doc/library.md): how a test decides, the expected
  signatures, the flow counter, what each test does, adding a test
- [doc/flow.md](doc/flow.md): the testbench, the fault list, the simulators,
  a campaign, faults without effect
- [doc/report.md](doc/report.md): reading the report, what each outcome says
  about the library, looking at single faults
- [doc/monitor.md](doc/monitor.md): the result monitor block, its protocol and
  its registers
- [doc/assumptions.md](doc/assumptions.md): what the library and the coverage
  figures assume about the system, and the limits of the flow

## License

Apache License 2.0, see [LICENSE](LICENSE).
