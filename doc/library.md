# The library

`sw/stl/` holds the self-tests. `stl.h` is the interface; everything a caller
needs is in that one header.

| file | holds |
| --- | --- |
| `stl.h` | the tests, their numbers, the flow counter, `stl_run()` |
| `stl_regfile.S`, `stl_alu.S` | the tests |
| `stl_asm.h` | what the tests share: the signature step, entry and return |
| `stl_expected.h` | the signature each test produces on a fault-free core |
| `stl_flow.S` | the flow counter |
| `stl_main.c` | runs every test on the testbench; also an example of a caller |

## Calling a test

Every test is a function of its own that takes no arguments and returns
`STL_PASS` (0), or anything else if the core did not behave as a fault-free one.
The tests do not depend on one another: call any of them, in any order.

```c
#include "stl.h"

if (stl_run(stl_regfile, STL_FLOW_STEP(STL_ID_REGFILE)) != STL_PASS) {
  /* the core is faulty */
}
```

`stl_run()` calls the test and checks the flow counter. What else the caller
has to provide is in [assumptions.md](assumptions.md).

## How a test decides

A test runs the instructions it is there to test and folds every result into a
32-bit signature. At the end it returns the signature XORed with the value a
fault-free core produces. The result is 0 when the two agree and shows what
differs otherwise; no comparison is made on the way.

The signature step, `SIG_ACC` in `stl_asm.h`, is one step of a 32-bit MISR with
a primitive polynomial:

```
sig = (sig << 1) ^ (sig[31] ? 0xaf : 0) ^ value
```

A plain rotate-and-xor is cheaper but repeats every 32 steps: the same wrong
bit folded in twice, 32 steps apart, cancels itself. A march over 16 registers
with two reads each is exactly 32 steps long, and faults did slip through that
way.

A signature must be the same wherever the test is linked and whoever assembles
it. So:

- Only results of the instructions under test go into it: no addresses, no
  return addresses, no counters.
- The tests are in assembly throughout, with `.option norvc`. The assembler
  otherwise picks 16-bit encodings by itself. A compressed instruction that is
  meant to be tested is written as one (`c.addi` and so on).

## The expected signatures

`stl_expected.h` is kept in the repository, so building the library needs no
simulator. It has to be written again whenever a test changes:

```sh
make expected         # write sw/stl/stl_expected.h again
make check-expected   # fail if it is not what `make expected` would write
```

Both need the fault-free simulator (`make sim`). They build the library with
`STL_GENERATE_EXPECTED` defined, which changes two things: a test returns its
signature as it is, without the XOR, and `stl_main` runs every test and reports
what each returned instead of stopping at the first non-zero value. The
testbench logs the values and `scripts/gen_expected.py` writes them down under
the names given by the `STL_ID_<NAME>` numbers in `stl.h`.

A test that was changed without this step does not pass `make golden`, nor the
fault-free run that every campaign starts with.

## The flow counter

A return value of 0 says a test passed only if the test was run. A fault can
send the call somewhere else, to code that returns at once with a 0 in `a0`.

Every test therefore adds a constant to the word `stl_flow` when it starts and
another just before it returns. For test number `id`:

| | adds |
| --- | --- |
| on entry | `STL_FLOW_ENTER(id)` = `0x1e2d0000 + id` |
| before returning | `STL_FLOW_EXIT(id)` = `0x00003c4b + (id << 16)` |
| a complete run | `STL_FLOW_STEP(id)`, the sum of the two |

`stl_run()` reads the counter before and after the call and returns

```c
result | ((stl_flow - before) ^ flow_step)
```

which is 0 only if the test returned 0 and the counter moved by exactly
`flow_step`. The two are ORed together, not tested one after the other.

| what happened | the counter moved by | `stl_run()` returns |
| --- | --- | --- |
| the test ran | `STEP` | the test's result |
| the test did not run at all | 0 | non-zero |
| it was entered, but did not reach its end | `ENTER` | non-zero |
| it was entered in the middle | `EXIT` | non-zero |
| another test ran | that test's `STEP` | non-zero |

An example from a campaign: bit 4 of the data read from the bus stuck at 0.
`stl_main` loads the address of `stl_regfile`, `0x0010057a`, from its table,
and gets `0x0010056a`. That is four instructions before the end of the test in
front of it: they run, and return, with `a0` still 0 from start-up. Without the
counter this is a pass. With it:

```
STL SIG cycle=211 test=1 value=0x1e2e3c4c
STL END cycle=223 result=FAIL test=1 signature=0x1e2e3c4c
```

`0x1e2e3c4c` is `STL_FLOW_STEP(1)`: the test returned 0, and the counter had
not moved.

What the counter cannot show is a caller that never makes the call, or a
caller whose branch to the failure path does not work. See
[assumptions.md](assumptions.md).

## Adding a test

1. Give it a number in `stl.h` (`STL_ID_<NAME>`) and declare the function.
2. Write `sw/stl/stl_<name>.S`. Include `stl_asm.h`, set `.option norvc`,
   start with `STL_ENTER STL_ID_<NAME>` and end, with the signature in `a0`,
   with `STL_RETURN STL_ID_<NAME>, STL_EXPECTED_<NAME>`. Both macros use
   `t0`-`t2`.
3. Add it to `tests[]` in `stl_main.c`.
4. `make expected`, and commit the new `stl_expected.h` with the test.

A test has to leave the callee-saved registers, `sp`, `gp` and `tp` as it found
them. `stl_regfile` uses every register, so it saves them to a block of its own
instead of the stack.

## The tests

**`stl_regfile`** treats the register file as a small memory with one write
port and two read ports. A March C- over the backgrounds all-zeros and all-ones
covers stuck bits and the write decoder; a pass that gives every register a
value of its own covers the two read multiplexers. Every read is made twice,
once through each read port. It is done in two halves, since a test cannot run
without registers of its own: x16-x31 with x10-x15 as working registers, then
x1-x15 with x28-x31.

**`stl_alu`** takes operands from a table of corner values and walking ones
and zeros and pairs each with several others. For every pair it does the
additions, subtractions, logic operations, shifts and comparisons, in the
register and the immediate forms, and folds each result in. The outcome of the
six branch comparisons goes in as bits.
