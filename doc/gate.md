# The library on a gate netlist

**English** | [繁體中文](zh-TW/gate.md)

The same campaign as on the RTL, on a gate netlist of the core: the fault sites
are the pins of the cells, not the signals of the RTL. How that works, and what
its limits are, is in the documentation of
[faultgrade](https://github.com/JingJerYen/faultgrade/blob/main/doc/gate.md),
which runs it. This page has what is particular to Ibex, and the results.

```sh
make gate                  # every step, and the FMEDA workbook
make fg CMD="gate report"  # the full report
```

## The netlist

Yosys maps `tb/stl_core.sv` to its own generic gates.

- `SYNTHESIS` is defined, so the code Ibex keeps for simulation only
  (assertions, coverage signals, `$display`) is not in the netlist.
- The four state machines of the core are re-encoded to one-hot, as in Ibex's
  own synthesis script: the controller's state is ten flops in the netlist,
  where the RTL has four bits.
- Ibex keeps the instruction in the ID stage twice to spread its load.
  Synthesis keeps one of the two.
- The only latch is the one in the clock gate.

## What it gives today

With Yosys 0.68 the core is 16,977 cells, 1,991 flops and one latch among
them, with 56,620 pins: 113,240 faults in 111 groups. Synthesis takes ten
seconds, the simulators four to seven minutes, and the campaign about eleven
minutes on a machine with 48 cores. The simulators take 1 GB, the groups'
netlists 230 MB.

For the library as it is (82,582 cycles):

| | faults | detected | |
| --- | --- | --- | --- |
| all faults | 113,240 | 101,663 | 89.78 % |
| without the 5,281 waived | 107,959 | 101,663 | 94.17 % |
| all faults, judged by the monitor | 113,240 | 101,690 | 89.80 % |

The same program in the RTL flow detects 56.52 % of 51,224 faults, and
76.06 % of those that are not waived. The two do not contradict
each other: a quarter of the RTL's fault list has no hardware behind it or
counts a net several times, and three quarters of the netlist's faults are in
logic the RTL has no signal for, most of which the tests exercise well.

The second row is the one to take for the diagnostic coverage (DC) of the
library for permanent faults;
[why](https://github.com/JingJerYen/faultgrade/blob/main/doc/gate.md#which-figure-to-take)
is in the documentation of faultgrade. It rests on what
[assumptions.md](assumptions.md) asks of the system, debug being off among it.

Of all faults, the weak blocks are the same in both flows: the control and
status registers (74 % of the faults of `cs_registers_i` itself), the prefetch
buffer (51 %), and the four debug registers, which no program can reach. In
the registers much of it is faults without effect, those of the debug logic
among them: without the waived ones `cs_registers_i` is at 92 %, and of the
1,280 faults of the four debug registers 1,024 are waived. In the prefetch
buffer nothing is waived.

## The two flows side by side

The output pin of a flop stuck is the fault on the register's bit in the RTL,
where the RTL fault is on the register itself and not on a port it is copied
to. For 3,655 of the 3,810 such faults whose name is also in the RTL fault
list, the two runs are the same in result, last cycle and signature. Of the
other 155, 64 are a different bit under the same number (registers declared
`[31:8]` and `[31:1]`; with the numbers set right they are the same too), 50 are
the instruction register, which the RTL has twice and synthesis once, and 9
belong to the re-encoded state machines. The last 32, on
`instr_expanded_id_o`, were not traced.

## Speed

| | cycles per second |
| --- | --- |
| RTL, nothing forceable | 2,300,000 |
| netlist, as it is | 350,000 |
| netlist, 512 pins that can be stuck | 240,000 |
| netlist, all 56,620 pins that can be stuck | about 4,000 |
