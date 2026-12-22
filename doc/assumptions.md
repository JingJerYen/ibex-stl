# Assumptions of use, and limits

**English** | [繁體中文](zh-TW/assumptions.md)

## Assumptions of use

The testbench stands in for the system the core is used in. What the library
and the coverage figures rely on it for is an assumption about that system.

### A watchdog outside the core

The system takes anything but a correct pass, at the expected time, for a
failure.

The software that reports the result runs on the core under test. A fault can
keep a test from returning, garble the report, or make the caller leave out a
test and report a pass early. No check made by that software can rule this out,
because the fault can hit the check as well: a comparison that ends in a branch
is of no use when the branch does not work.

The coverage figures count two outcomes as detected on this assumption: a run
that gives no result in time (`hang`), and one that ends without a result the
testbench can read (`abnormal`). A pass that arrives early is not counted; it
is among the `observed` faults. How early a pass a watchdog rejects depends on
how tight its window is, and that is the system's choice.

### A monitor that checks the results, for the second set of figures

The report gives a second set of figures, for a system that goes further: its
monitor is sent the result of every part of a test and checks that each part
reported, in order, with a pass, and in time, before it accepts the program's
pass. This is what catches the pass that arrives early, and the program that reports a pass
after a test has failed. Those figures assume:

- The system has such a monitor, outside the core, and acts on it.
- A fault of the core is not a fault of the monitor. The model in the
  testbench has no faults.
- The monitor knows the parts and their order by itself; the core does not
  tell it what to expect.
- Its window for the time between two reports is as tight as the one the
  campaign used, which the report prints.

`extra/stl_monitor.sv` is a block of this kind; see [monitor.md](monitor.md).

### A trap handler

A trap during a test is a failure, and the handler reports it. The exception:
`stl_trap`, `stl_irq`, `stl_decode` and `stl_pmp` take traps on purpose. They
put a vector of their own into `mtvec` while they run and put the system's
back before they return, so the system's handler never sees their traps.

Most traps in a campaign are bus errors, raised because the fault made the core
access an address the testbench does not answer. A system with another memory
map sees other traps; see
[the outcomes](https://github.com/JingJerYen/faultgrade/blob/main/doc/report.md#the-outcomes).

### The caller

- Machine mode, with interrupts off while a part of a test runs. `stl_run()`
  turns them off, and back on if they were. Parts use registers an interrupt
  needs: the stack pointer holds a value of the test in `stl_regfile`, points
  into the library's data in `stl_loadstore` and `stl_zc`, and in `stl_trap` with
  Zcmp; `stl_csr`, `stl_trap`, `stl_irq`, `stl_decode` and `stl_pmp` write the
  registers of a trap. Between two parts interrupts may be on: an interrupt
  waits for the end of one part at most, no more than 5,000 cycles with a
  memory that never waits. See
  [library.md](library.md#interrupts-and-why-there-are-parts).
- A non-maskable interrupt cannot be turned off: one that arrives during
  `stl_csr`, `stl_trap`, `stl_irq`, `stl_decode` or `stl_pmp` is lost or makes
  the part fail.
- The application calls every part once in each fault tolerant time interval, in
  any order. The coverage figures are for all of them together. A part that is
  left out leaves the faults it alone finds.
- No part is called from a trap handler. `stl_trap`, `stl_irq`, `stl_decode`
  and `stl_pmp` raise traps of their own, which would then be traps within a
  trap.
- The caller checks the flow counter, as `stl_run()` does.
- The linker script places the library's two sections, `.stl_data` in RAM and
  `.stl_far` as far from the rest of the library as it can; see
  [library.md](library.md#memory). The tests write to `.stl_data` and to
  nothing else, the stack included.
- The core is reset once before the library runs.

### What a test changes

Registers of the core that the application may be using. Each part puts them
back before it returns, with these exceptions:

- `stl_csr_1` to `_7` stop `mcycle` and `minstret` while they run. The counters
  come back behind by the length of the part; if the caller had them stopped,
  they come back as they were. `stl_decode_4` does the same to `minstret` for a
  few instructions.
- `stl_trap`, `stl_irq`, `stl_decode` and `stl_pmp` raise and return from
  traps, and `stl_csr` writes the Ibex register `cpuctrlsts`. The core's
  `double_fault_seen_o` output is not raised by any of it, provided the test
  was not called from a handler.

### The system around `stl_trap`, `stl_irq`, `stl_csr` and `stl_pmp`

- The two addresses given for bus errors answer a load, a store and a fetch
  with an error, and a store to them does nothing else. The word behind each
  is read by a load that starts in the word before; nothing is written there,
  and it may answer with an error or not.
- The interrupts that `stl_irq` raises are not pending for any other reason
  while it runs, and nothing in the system reacts to them by itself.
- `stl_csr` assumes that the fetch of an instruction takes fewer than 32
  cycles.
- With a PMP, `stl_trap_0` takes entry 0 for as long as it runs user-mode code,
  and puts it back. Entry 0 is not locked, nor is entry 1 if it takes its lower
  bound from entry 0 (TOR), and `mseccfg` is 0, as it is after a reset. The
  entries the application has set up let machine mode run the library and use
  its memory.
- Each part of `stl_pmp` takes the whole PMP for as long as it runs, and puts
  it back. The entries of the application are not in force in that time:
  nothing else may rely on them, which nothing does if interrupts are off. It can do so only if
  nothing is locked for good. With `mseccfg.MML` or `mseccfg.MMWP` set, or an
  entry locked while `mseccfg.RLB` is 0, nothing but a reset undoes that. A
  part then changes nothing and returns at once, and not with `STL_PASS`. A
  system that locks entries calls them before it does, when it starts, and
  leaves them out afterwards.
- `stl_pmp` asks the PMP about addresses in its own code and data only. What is
  to be refused does not leave the core.

### The core's configuration and inputs

- The configuration of the core is the one the library was built for
  (`stl_config.h` and `stl_expected.h` in `stl/config/<configuration>/`). The
  figures in this documentation are for Ibex `small`.
- The inputs tied to a constant there never change. The fault analysis takes
  them as constants. Every other input, the interrupts among them, may do
  anything.
- **Debug is off.** The debug request is one of the inputs tied to 0: the
  system does not let a debugger halt the core while it is in use. A program
  cannot enter debug mode by itself, so the debug registers (`dcsr`, `depc`,
  `dscratch0`, `dscratch1`) and whatever else only works in debug mode never
  do anything, and their faults count as having no effect wherever the
  analysis can show that. A system that debugs in the field has to cover
  that logic some other way.
- Only the outputs that `tb/stl_core.sv` brings out are watched by the system.
  A fault whose effect reaches none of them is taken to have no effect.

## Limits

- **Two fault lists, two figures.** In the RTL flow a fault is a bit of a
  signal, in the gate-level flow a pin of a cell. The coverage of one cannot be
  quoted for the other; see [gate.md](gate.md#what-it-gives-today). The
  gate-level flow has
  [limits of its own](https://github.com/JingJerYen/faultgrade/blob/main/doc/gate.md#limits),
  its generic netlist above all.
- **Two-state simulation, assertions off.** A fault drives the design into
  states its assertions rule out, and they would stop the simulation.
- **The bus never makes the core wait in a campaign.** The testbench grants
  every request at once and answers in the next cycle. The logic that handles
  a late grant is not exercised, so its faults cannot be detected here. The
  testbench can make the core wait (`+bus_wait`); that is used to check that
  the signatures do not depend on timing, not for the fault runs.
- **What cannot be undone in a PMP is not tested**: that an entry locked while
  `mseccfg.RLB` is 0 can no longer be written, and what `mseccfg.MML` and
  `mseccfg.MMWP` change. Only a reset clears these. What a locked entry
  allows in machine mode is tested, with `mseccfg.RLB` set.
- **The last steps of `cm.popret` and `cm.popretz` are never held up.** The
  decoder has to stay at a step of these instructions while the one before it
  is not done. `stl_zc` sees to that for the loads, the stores and the moves,
  but nothing in the core makes the steps after the last load wait.
- **Debug mode is not tested.** The debug request is tied off (see above),
  and a program cannot get there by itself.
- **The high address bits never change.** Code and data are in one megabyte,
  so the bits of the program counter and of the data address above that are
  the same throughout, and half of their stuck-at faults have no effect.
- **The fault analysis is conservative**, so faults without effect remain among
  the undetected ones. In particular it cannot judge a bit that the netlist
  ties straight to a constant when that bit is held at the other value.
- **A blind spot of the analysis.** A procedural block that calls a function
  which reads a variable of the module is not seen as reading that variable;
  see `readback` in `faultgrade/enumerate.py` of faultgrade. Injecting the
  waived faults all the same is what guards this case.
