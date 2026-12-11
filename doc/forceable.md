# How Verilator forces a signal

The campaign injects a stuck-at fault by forcing one bit of one signal through
VPI. Only the signals of one chunk are marked `forceable`; everything else in
the model is left to Verilator's optimiser, which may merge it with whatever
drives it. This page shows, on a toy design, why that is safe: a fault forced
on a signal reaches the readers of that signal and nothing upstream of it,
however much of the surrounding logic was merged.

Everything below was run with Verilator 5.052 and `-O3`.

## The toy design

`c` is driven by `b`, which is driven by `a`. It is read by a procedural
block, by an output, and two levels down the hierarchy by a wire and a flop.

```systemverilog
module leaf(input logic clk, input logic x, output logic y, output logic q);
  assign y = x;
  always_ff @(posedge clk) q <= x;
endmodule

module mid(input logic clk, input logic x, output logic y, output logic q);
  leaf u_leaf(.clk, .x, .y, .q);
endmodule

module top(input logic clk, input logic in,
           output logic a_o, output logic b_o, output logic c_o,
           output logic y_o, output logic q_o);
  logic a, b, c, d;
  assign a = in;
  assign b = a;
  assign c = b;
  always_comb d = c;
  assign a_o = a;
  assign b_o = b;
  assign c_o = d;
  mid u_mid(.clk, .x(c), .y(y_o), .q(q_o));
endmodule
```

One model is built per signal, with only that signal forceable, the way a
chunk is built:

```
`verilator_config
public_flat_rw -module "top" -var "c"
forceable      -module "top" -var "c"
```

A small driver holds `in` at 0, forces the signal to 1 through VPI, runs two
clock cycles and prints what each reader sees:

```cpp
#include "Vtop.h"
#include "verilated.h"
#include "verilated_vpi.h"
#include <cstdio>

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  Vtop t;
  t.in = 0;
  t.clk = 0;
  t.eval();
  vpiHandle h = vpi_handle_by_name((PLI_BYTE8*)argv[1], nullptr);
  s_vpi_value v;
  v.format = vpiIntVal;
  v.value.integer = 1;
  vpi_put_value(h, &v, nullptr, vpiForceFlag);
  for (int i = 0; i < 4; i++) { t.clk = !t.clk; t.eval(); }
  std::printf("force %-22s a=%d b=%d c=%d leaf.y=%d leaf.q=%d\n", argv[1],
              t.a_o, t.b_o, t.c_o, t.y_o, t.q_o);
}
```

```sh
verilator --cc --exe --build -O3 --vpi --top-module top -Mdir obj_c c.vlt top.sv main.cpp
obj_c/Vtop TOP.top.c
```

## What the readers see

| forced to 1 | a | b | c (`c_o`, through `d`) | leaf.y | leaf.q |
| --- | --- | --- | --- | --- | --- |
| `a` | 1 | 1 | 1 | 1 | 1 |
| `b` | 0 | 1 | 1 | 1 | 1 |
| `c` | 0 | 0 | 1 | 1 | 1 |
| `d` | 0 | 0 | 1 | 0 | 0 |
| `u_mid.x` | 0 | 0 | 0 | 1 | 1 |
| `u_mid.u_leaf.x` | 0 | 0 | 0 | 1 | 1 |

In every row the forced signal and what it drives change, and nothing
upstream of it does.

## Why: the force is rewritten before anything is optimised

`forceable` does not overwrite the signal. Verilator adds three variables next
to it and turns every read of the signal into a read of a new one. In the model
where `c` is forceable:

| variable | holds |
| --- | --- |
| `c` | the value its driver gives it, as without the force |
| `c__VforceEn` | which bits are forced |
| `c__VforceVal` | the value they are forced to |
| `c__VforceRd` | what every reader of `c` reads: `(c__VforceEn & c__VforceVal) \| (~c__VforceEn & c)` |

A VPI force with `vpiForceFlag` only sets bits of `c__VforceEn` and
`c__VforceVal`. Because the read value is computed bit by bit, a single forced
bit leaves the others following the driver.

The order in which Verilator does this matters. With `--dump-tree` it writes
its internal tree to a file after every pass, numbered in the order the passes
run, so the order can be seen rather than assumed:

```sh
verilator --cc -O3 --vpi --top-module top --dump-tree -Mdir dump_c c.vlt top.sv
ls dump_c/*.tree
for f in dump_c/Vtop_054_force.tree dump_c/Vtop_055_dfg-optimize.tree; do
  echo "$f"; grep -oE 'top__DOT__[a-d](__VforceRd)? \[(LV|RV)\]' "$f" | sort | uniq -c
done
```

Each line counts the places in the tree where a variable is written (`[LV]`)
or read (`[RV]`):

```
dump_c/Vtop_054_force.tree
      1 top__DOT__a [LV]
      2 top__DOT__a [RV]
      1 top__DOT__b [LV]
      2 top__DOT__b [RV]
      1 top__DOT__c [LV]
      6 top__DOT__c [RV]
      3 top__DOT__c__VforceRd [LV]
      5 top__DOT__c__VforceRd [RV]
      1 top__DOT__d [LV]
      1 top__DOT__d [RV]
dump_c/Vtop_055_dfg-optimize.tree
      1 top__DOT__c [LV]
      6 top__DOT__c [RV]
      3 top__DOT__c__VforceRd [LV]
      3 top__DOT__c__VforceRd [RV]
```

Every read of `c` that remains is in logic Verilator adds for the force: the
assignments to `c__VforceRd` and to another helper of its own,
`c__VforceRHS0__TOP`. No other reader is left on `c`. The numbers and names of the passes are those of Verilator
5.052 and may differ in other versions. Read together:

| pass | the tree afterwards |
| --- | --- |
| `054_force` | `a`, `b`, `c` and `d` are still separate variables. Every read of `c` is now a read of `c__VforceRd`; reads of `a` and `b` are untouched. |
| `055_dfg-optimize` | `a` and `b` are gone. Their readers read `in`, and `c` itself is assigned `in`. `c__VforceRd` is still there, and the readers of `c` still read it. |

So the merge does happen: `a`, `b` and the driven value of `c` all become `in`.
What is merged is the value before the force. The optimiser may only replace
one expression by another that is always equal to it; `c__VforceRd` equals `in`
only while the force is off, so the readers of `a` can never be made to read
it. The generated C++ shows the result:

```cpp
vlSelfRef.a_o = vlSelfRef.in;                     // readers of a
vlSelfRef.b_o = vlSelfRef.in;                     // readers of b
vlSelfRef.top__DOT__c = vlSelfRef.in;             // c as driven
vlSelfRef.top__DOT__c__VforceRd = ...;            // c as read, see above
vlSelfRef.c_o = vlSelfRef.top__DOT__c__VforceRd;  // readers of c
vlSelfRef.y_o = vlSelfRef.top__DOT__c__VforceRd;
vlSelfRef.q_o = vlSelfRef.top__DOT__c__VforceRd;
```

This is how a SystemVerilog `force` behaves as well: every reader of the forced
variable sees the forced value until it is released, and its driver goes on
computing the value it would otherwise have.

## What the flow relies on

- **`public_flat_rw` next to `forceable`.** It keeps the forced variable itself
  from being optimised away, and VPI finds no signal without it.
- **Verilator's optimiser being correct.** Merging two things that are not
  equal would be a bug that breaks fault-free simulation as much as a forced
  one. The pass order above was observed on the toy, not read from Verilator's
  sources.
- **A read-back check on every run.** After forcing, `tb/main.cpp` reads
  `x__VforceEn` and the signal back and aborts the run (`not_injectable`)
  unless exactly the intended bit is forced and reads its stuck value.

## Two consequences for the fault list

- **A variable written and then read in the same procedural block.** Every
  read of it becomes a read of the forced value, including the reads in that
  block of an intermediate value it held before its last assignment. A
  synthesised netlist has a separate wire for that intermediate value, so it
  does not show this path, and the fault analysis never calls a fault on such
  a variable unobservable (`readback` in `flow/stlflow/enumerate.py`).
- **The same wire under several names.** `a`, `b` and `c` above are three fault
  sites, and they are not equivalent: forcing `a` reaches everything `a` feeds,
  forcing `c` only what `c` feeds. In a gate netlist they are one net and one
  pair of faults, which is one reason RTL and gate-level fault counts differ.
