# ibex-stl

**English** | [繁體中文](README.zh-TW.md)

A software test library (STL) for the
[Ibex](https://github.com/lowRISC/ibex) RISC-V core, and the setup that measures
its diagnostic coverage. [faultgrade](https://github.com/JingJerYen/faultgrade)
injects every stuck-at fault in simulation, on the RTL and on a gate netlist.

The tests cover the register file, ALU, multiplier and divider, control and
status registers, exceptions, interrupts, loads and stores, branches and the
instruction decoder, and, where the core has them, Zcb/Zcmp, physical memory
protection (PMP) and bit manipulation.

## Results

### Diagnostic coverage

Stuck-at faults on the pins of a generic Yosys gate netlist:

| configuration | faults | safe (waived) | remaining | detected | DC |
| --- | ---: | ---: | ---: | ---: | ---: |
| `small` | 113,240 | 5,281 | 107,959 | 101,652 | **94.16 %** |
| `maxperf` | 140,688 | 4,656 | 136,032 | 127,466 | **93.70 %** |

DC = detected / remaining, so safe faults are excluded. A fault is waived only
when the analysis proves that it has no effect; none is waived by hand. The
`maxperf-pmp*` configurations have no gate-level campaign yet. Details are in
[doc/gate.md](doc/gate.md), the conditions in
[doc/assumptions.md](doc/assumptions.md).

What detects them, as a share of the detected faults:

| | `small` | | `maxperf` | |
| --- | ---: | ---: | ---: | ---: |
| the library: a test returns a failure | 81,069 | 79.8 % | 104,445 | 81.9 % |
| the trap handler: an unexpected trap | 10,011 | 9.8 % | 11,901 | 9.3 % |
| the watchdog: no result in time | 9,648 | 9.5 % | 10,094 | 7.9 % |
| the system: an end without a valid result | 924 | 0.9 % | 1,026 | 0.8 % |

6,913 and 7,943 of the traps are bus errors. Their number depends on the memory
map: the testbench answers every address outside its 1 MiB of RAM and its
control block with one.

### Size and run time

| configuration | core | code and constants | `.stl_far` | `.stl_data` (RAM) | parts | cycles | longest part |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `small` | RV32IMC | 31,972 | 184 | 200 | 26 | 84,991 | 4,706 |
| `maxperf` | + Zcb, Zcmp, write-back stage, branch target ALU, single-cycle multiplier | 40,336 | 184 | 368 | 34 | 107,298 | 4,531 |
| `maxperf-pmp` | + PMP, 16 entries | 59,792 | 192 | 504 | 80 | 282,909 | 4,841 |
| `maxperf-pmp-bmbalanced` | + Zba, Zbb, Zbs | 63,196 | 192 | 504 | 86 | 302,856 | 4,841 |
| `maxperf-pmp-bmfull` | + Zbc, Zbkb, Zbkx | 63,196 | 192 | 504 | 86 | 308,676 | 4,841 |

Sizes in bytes, for the library alone. Cycles are for all tests on a fault-free
core, with a memory that never waits; the longest part is how long an interrupt
may have to wait. The tests use no stack. Figures per part are in
[doc/library.md](doc/library.md#size-and-run-time).

## Using the library

`stl/` is self-contained; [stl/README.md](stl/README.md) has the build command.
`make lib` builds it as an archive. Every test is divided into parts. A part is a
function that depends on no other, takes at most 5,000 cycles, and returns
`STL_PASS` or something else:

```c
#include "stl.h"

if (stl_run(stl_csr_3, STL_FLOW_STEP(STL_PART(CSR, 3))) != STL_PASS) {
  /* the core is faulty */
}
```

`stl_run()` holds interrupts off while the part runs; between two parts they can
be on. `STL_PARTS()` lists all parts of a configuration, see
[doc/library.md](doc/library.md#calling-a-test).

The system provides:

- a call in machine mode, outside any trap handler;
- a watchdog outside the core, and a handler for unexpected traps;
- an address that answers with a bus error (`stl_trap`) and a way to raise
  interrupts (`stl_irq`), both named in `stl_config.h`. After a change there,
  `make expected` regenerates the signatures;
- a place for `.stl_data` and `.stl_far` in the linker script, see
  [doc/library.md](doc/library.md#memory).

[doc/assumptions.md](doc/assumptions.md) has the complete list.

## Running the campaigns

Requirements:

- Ibex at commit `743aa1ac58a2`
- Verilator 5.052 or later
- a RISC-V GCC for `rv32imc`
- Python 3.11 or later with `pyslang` and `PyYAML`, and `openpyxl` for the FMEDA
  workbook
- [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) (Yosys with
  slang, `yices-sat`) for `waive` and the `gate-*` targets

[docker/Dockerfile](docker/Dockerfile) has all of them in the versions used
here. It expects this repository, Ibex and the build directory at
`/work/ibex-stl`, `/work/ibex` and `/work/ibex-build`.

```sh
git clone --recurse-submodules https://github.com/JingJerYen/ibex-stl.git
git clone https://github.com/lowRISC/ibex.git
git -C ibex checkout 743aa1ac58a2
cd ibex-stl
make check-tools
```

Paths and tools are set in `local.mk`, see
[local.mk.example](local.mk.example). Output goes to `../ibex-build`.

```sh
make golden     # the library on a fault-free core
make rtl        # the RTL campaign, and its coverage
make report     # the full report
make gate       # the gate-level campaign, and the FMEDA workbook
```

Add `CONFIG=<name>` for a configuration other than `small`. `make rtl` and
`make gate` do each step only if it has to be done, and an interrupted campaign
continues where it stopped. `make fg CMD="..."` runs any other command of
faultgrade, such as `make fg CMD="gate report"` or `make fg CMD=status`.

## Repository

| | |
| --- | --- |
| `stl/` | the library |
| `sw/` | programs for the testbench: the library's runner, its checks, start-up code |
| `tb/` | the testbench |
| `faultgrade/` | the fault simulation tool, a submodule; set up in `faultgrade.toml` and `rtl.f` |
| `doc/` | [library](doc/library.md), [assumptions and limits](doc/assumptions.md), [flow](doc/flow.md), [gate level](doc/gate.md) |

[Releases](https://github.com/JingJerYen/ibex-stl/releases) contain the library
and the reports of its campaigns.

## License

Apache License 2.0, see [LICENSE](LICENSE).
