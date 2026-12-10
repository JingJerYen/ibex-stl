# ibex-stl

A software self-test library (STL) for the [Ibex](https://github.com/lowRISC/ibex)
RISC-V core, together with an open-source flow that measures what the library
detects: every stuck-at fault in the RTL is injected in simulation, one at a
time, and the outcome recorded.

**Status: early.** The flow runs end to end; the library has two test routines
(register file, ALU). Faults are injected at RTL level only.

## What you need

- The Ibex sources (by default in `../ibex`)
- [Verilator](https://verilator.org) 5.052 or later
- A RISC-V GCC that can build `rv32imc` (`riscv64-unknown-elf-gcc` by default)
- Python 3.11 or later with [pyslang](https://pypi.org/project/pyslang/)
- For the fault analysis (`make waive`): [Yosys](https://github.com/YosysHQ/yosys)
  with the [slang frontend](https://github.com/povik/yosys-slang). Both come
  with the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).

Everything that is built goes to `../ibex-build`. Set `IBEX_ROOT` and `BUILD`
to use other places.

## Running a campaign

```sh
make faults     # list the fault sites and cut them into chunks
make waive      # find the faults that cannot have any effect (YOSYS=<path to yosys>)
make sims       # build the simulators: one fault-free, one per chunk
make golden     # build the library and record its fault-free signatures
make campaign   # inject every fault
make report     # coverage by unit
```

`make campaign` can be interrupted; run it again and it continues. `make waive`
is optional and can be run at any point; the report takes it in when it is there.

## How it works

- `tb/` is a small testbench: one Ibex core in the `small` configuration, a
  RAM, and a control block through which the program reports its result.
  `tb/stl_core.sv` holds the core alone, with its configuration and the inputs
  that are taken to be static; see [Assumptions of use](#assumptions-of-use).
- `flow/stlflow` lists every net and variable below the core
  (`faults`), builds simulators in which those signals can be forced
  (`build`), and runs the program once per fault (`run`).
- A fault is one bit of one signal held at 0 or 1 from the moment the program
  asks for it until the end of the run. It is forced through VPI on a signal
  Verilator was told to make `forceable`.
- Simulation slows down sharply with the number of forceable signals, so they
  are spread over several simulators (`chunk_signals` in `stl.toml`). Each one
  is first checked to behave exactly like the simulator with none.

### Outcomes

| outcome | meaning |
| --- | --- |
| `detected_signature` | the library's own signature check failed |
| `detected_trap` | the program took a trap it did not expect |
| `detected_hang` | the program did not finish within the cycle limit |
| `abnormal_end` | the run ended without the program reporting a result |
| `undetected_observed` | the program passed, but the core's outputs differed from the fault-free run at some point |
| `undetected_silent` | the program passed and the core's outputs never differed |

The report keeps the detection mechanisms apart. A signature mismatch is the
library's own doing; a trap needs a handler that reports it; a hang needs a
watchdog outside the core.

### Faults without effect

Many faults cannot be detected by any program, because they change nothing
that leaves the core: the logic of a feature the configuration switches off,
a bit that never changes held at the value it has anyway. `make waive` finds
them on a gate netlist of `tb/stl_core.sv`, without simulation:

| reason | meaning |
| --- | --- |
| `CONST0`, `CONST1` | the bit always has this value, so holding it there changes nothing |
| `UNOBSERVABLE` | nothing the bit can change ever reaches an output of `stl_core` |

`flow/stlflow/waive.py` describes how each is decided. The analysis only
waives what it can show; in doubt a fault is kept.

The report gives coverage twice, over all faults and over the faults that are
not waived. Waived faults are injected like any other, as a check on the
analysis: one that does anything but pass silently is reported as an error.

## Assumptions of use

The testbench stands in for the system the core is used in. What the library
relies on it for is an assumption about that system:

- a watchdog that notices when the library does not finish in time;
- the configuration and the static inputs of `tb/stl_core.sv`: the inputs tied
  to a constant there never change. The fault analysis takes them as
  constants. Every other input, the interrupts and the debug request among
  them, may do anything;
- only the outputs that `tb/stl_core.sv` brings out are watched by the system;
- the core is reset once before the library runs.

## Limits

- RTL-level faults are not gate-level faults: the fault list and the coverage
  are not comparable with numbers from a synthesized netlist.
- Simulation is two-state, and the design's assertions are switched off, since
  a fault drives it into states they rule out.
- The fault analysis is conservative, so faults without effect remain among
  the undetected ones. In particular it cannot judge a bit that the netlist
  ties straight to a constant when that bit is held at the other value.
- A procedural block that calls a function which reads a variable of the
  module is not seen as reading that variable; see `readback` in
  `flow/stlflow/enumerate.py`. The check against simulation is what guards
  this case.

## License

Apache License 2.0, see [LICENSE](LICENSE).
