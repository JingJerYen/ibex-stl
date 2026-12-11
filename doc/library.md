# The library

`sw/stl/` holds the self-tests. `stl.h` is the interface; everything a caller
needs is in that one header.

| file | holds |
| --- | --- |
| `stl.h` | the tests, their numbers, the flow counter, `stl_run()` |
| `stl_<name>.S` | the tests, one file each |
| `stl_config.h` | what two of the tests have to be told about the system |
| `stl_asm.h` | what the tests share: the signature step, entry and return |
| `stl_operands.inc` | the operand table of the data-path tests |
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
  return addresses, nothing that depends on how long something took. Where an
  address is the result, a return address or a saved program counter, the
  difference to the address it should be goes in, which is 0.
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

`make golden` runs the library three more times with the testbench's bus
making the core wait, differently each time (`+bus_wait=<seed>`). The
signatures must not change with that.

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
instead of the stack. A test that changes a control and status register puts
it back before it returns; its file says which ones it touches.

## What the system has to tell the library

Six of the tests need nothing from outside the core. Two need something from
the system, and `stl_config.h` is where it is named. The file in the repository
describes the testbench.

| | used by | for |
| --- | --- | --- |
| `STL_CFG_BUS_ERROR_ADDR_0`, `_1` | `stl_trap` | two addresses that answer a load, a store and a fetch with a bus error |
| `STL_CFG_IRQ_REG`, `STL_CFG_IRQ_LATER_REG` | `stl_irq` | a register that raises the core's interrupts, at once and after a delay |
| `STL_CFG_IRQ_MASK`, `STL_CFG_IRQ_NMI` | `stl_irq` | which interrupts it can raise |

Without the bus-error addresses that part of `stl_trap` is left out; without
the interrupt register `stl_irq` is not built. A change here changes the
signatures: run `make expected` again.

`stl_branch` has two pieces of code in sections of their own, `.stl_far_a` and
`.stl_far_b`. The linker script decides where they go. `sw/common/link.ld` puts
them a third and two thirds into the RAM, so that the jumps between them and
the rest use the high bits of the program counter and of the jump offset. The
test passes wherever they are.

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

**`stl_muldiv`** runs the four multiplications over pairs from the same table.
A division takes some forty cycles, so the four divisions get fewer pairs,
picked for what the divider is made of: a walking one as dividend and as
divisor, all-ones and alternating dividends, division by zero and the signed
overflow.

**`stl_csr`** has three parts. The registers that hold a constant in this
configuration are read, the writable ones after an attempt to write them. The
registers that hold state get patterns through each of the six CSR
instructions and are read back. The two counters are stopped, written and
read, and then made to count from 2^k - 1 for every k, which carries through
exactly k bits. `minstret` counts instructions, so every bit of the result
goes into the signature. `mcycle` counts cycles, and how many cycles three
instructions take differs from system to system: its result goes in from bit
8 upwards, on the assumption that they take fewer than 256.

**`stl_trap`** raises every exception the core can raise by itself, in machine
mode and in user mode, and the bus errors if the system has an address for
them. It takes over the trap vector for this. Its handler folds in the cause,
the trap value, the status register, and the difference between the saved
address and the address of the instruction that was meant to trap, and returns
behind that instruction.

**`stl_irq`** raises the core's interrupts through the register named in
`stl_config.h` and takes them with a handler of its own: each one alone, all
at once in the order of their priority, with and without their enable bits,
in user mode, as the wake-up of `wfi`, and the non-maskable one with what its
return restores. The handler folds in which vector was entered, the cause, the
status register, and whether the interrupt was taken at the instruction after
the one that enabled it.

**`stl_loadstore`** works on a few words of its own: patterns written and read
back, stores and loads of every width at each of the four byte offsets, which
includes the accesses that cross a word boundary, offsets with every bit of
the immediate at 0 and at 1, and the 16-bit forms.

**`stl_branch`** is about where the program goes: `jal` and `jalr` forwards
and backwards and the return addresses they leave, every conditional branch
taken and not taken, the 16-bit jumps and branches, 32-bit instructions that
start in the middle of a word, and the jumps to the two far pieces of code.
The signature gets a number for every place the program passes.

| test | code, bytes | cycles on the testbench |
| --- | --- | --- |
| `stl_regfile` | 11,736 | 3,200 |
| `stl_alu` | 956 | 60,400 |
| `stl_muldiv` | 708 | 49,900 |
| `stl_csr` | 5,944 | 12,800 |
| `stl_trap` | 3,280 | 3,700 |
| `stl_irq` | 1,172 | 3,900 |
| `stl_loadstore` | 5,112 | 1,800 |
| `stl_branch` | 2,458 | 600 |
