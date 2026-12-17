# The library

`stl/` holds the self-tests, and is all a system needs of this repository.
`stl.h` is the interface; everything a caller needs is in that one header.

| file in `stl/` | holds |
| --- | --- |
| `include/stl.h` | the tests, their numbers, the flow counter, `stl_run()` |
| `src/stl_<name>.S` | the tests, one file each |
| `src/stl_asm.h` | what the tests share: the signature step, entry and return |
| `src/stl_operands.inc` | the operand table of the data-path tests |
| `src/stl_flow.S` | the flow counter |
| `config/<name>/stl_config.h` | what some of the tests have to be told about the system and the core |
| `config/<name>/stl_expected.h` | the signature each test produces on a fault-free core |

`<name>` is a configuration of Ibex, `small` unless `make` is given another
`CONFIG` ([which there are](../README.md#size-and-run-time)).
The two files in a directory belong together: the signatures are those of this
configuration on the system `stl_config.h` describes, which is the testbench.
`make STL_CONFIG=<directory>` builds with another pair.

`make lib` builds the library as an archive, `lib/libstl.a` in the build
directory, with the three headers in `lib/include/`. What `stl_config.h` and
`stl_expected.h` say is built into it: the copies are there to tell what the
archive was built for, and changing them changes nothing. Link it like any
other archive, with a linker script that places the library's
[two sections](#memory). `make golden` runs the library linked from it, too.

`sw/stl/stl_main.c` is not part of the library. It runs every test on the
testbench, and is an example of a caller.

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
make expected         # write stl_expected.h of the configuration again
make check-expected   # fail if it is not what `make expected` would write
```

Both need the fault-free simulator (`make sim`). They build the library with
`STL_GENERATE_EXPECTED` defined, which changes two things: a test returns its
signature as it is, without the XOR, and `stl_main` runs every test and reports
what each returned instead of stopping at the first non-zero value. The
testbench logs the values and `scripts/gen_expected.py` writes them down under
the names given by the `STL_ID_<NAME>` numbers in `stl.h`. Every configuration
has a file of its own, so this is done once for each, with `CONFIG=<name>`.

A test that was changed without this step does not pass `make golden`, nor the
fault-free run that every campaign starts with.

`make golden` runs the library three more times with the testbench's bus
making the core wait, differently each time (`+bus_wait=<seed>`). The
signatures must not change with that.

Nor with where the library is. `make golden` links it once more with a second
linker script, `sw/stl_check/alternate_layout.ld`, that has the code, the data,
`.stl_far` and the stack in other places. That run has to pass with the same
`stl_expected.h`. A test that lets an address into its signature, the stack
pointer or the address of its data, fails there; in the place it was written
for it passes, since the expected values were made in that place.

What does change with the place is how long the tests take: 159,024 cycles
or 162,066 for all of them, depending on which half of a word the code starts
in. And what a fault campaign finds: a fault in an address bit shows only
where the address has the other value.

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
`stl_main` loads the address of `stl_regfile`, `0x00106414`, from its table,
and gets `0x00106404`. That is four instructions before the end of the test in
front of it: they run, and return, with `a0` still 0 from start-up. Without the
counter this is a pass. With it:

```
FG TEST cycle=107 test=1 value=0x1e2e3c4c
FG END cycle=119 result=FAIL test=1 value=0x1e2e3c4c
```

`0x1e2e3c4c` is `STL_FLOW_STEP(1)`: the test returned 0, and the counter had
not moved.

What the counter cannot show is a caller that never makes the call, or a
caller whose branch to the failure path does not work. See
[assumptions.md](assumptions.md).

## Adding a test

1. Give it a number in `stl.h` (`STL_ID_<NAME>`) and declare the function.
2. Write `stl/src/stl_<name>.S`. Include `stl_asm.h`, set `.option norvc`,
   start with `STL_ENTER STL_ID_<NAME>` and end, with the signature in `a0`,
   with `STL_RETURN STL_ID_<NAME>, STL_EXPECTED_<NAME>`. Both macros use
   `t0`-`t2`.
3. Add it to `tests[]` in `sw/stl/stl_main.c`.
4. `make expected` for every configuration, and commit the new
   `stl_expected.h` files with the test.
5. Add it to both rounds in `sw/stl_check/stl_check.S`, and run `make golden`.

A test has to leave the callee-saved registers, `sp`, `gp` and `tp` as it found
them. `stl_regfile` uses every register, so it saves them to a block of its own
instead of the stack. A test that changes a control and status register puts
it back before it returns; its file says which ones it touches.

A test writes to no memory but its own, which goes into the section
`.stl_data`:

```
  .section .stl_data, "aw", @nobits
```

It must not rely on what is there when it is called, nor on the state the
caller left in the control and status registers. `make golden` checks all of
this; see [below](#the-check-of-the-library).

## What the system has to tell the library

All but two of the tests need nothing from outside the core. Two need something from
the system, and `stl_config.h` is where it is named. The files in
`stl/config/` describe the testbench.

| | used by | for |
| --- | --- | --- |
| `STL_CFG_BUS_ERROR_ADDR_0`, `_1` | `stl_trap` | two addresses that answer a load, a store and a fetch with a bus error; the word behind each is read as well |
| `STL_CFG_IRQ_REG`, `STL_CFG_IRQ_LATER_REG` | `stl_irq` | a register that raises the core's interrupts, at once and after a delay |
| `STL_CFG_IRQ_MASK`, `STL_CFG_IRQ_NMI` | `stl_irq` | which interrupts it can raise |

Without the bus-error addresses that part of `stl_trap` is left out; without
the interrupt register `stl_irq` is not built. A change here changes the
signatures: run `make expected` again.

The same file says what the core has beyond RV32IMC: `STL_CFG_ZCB`,
`STL_CFG_ZCMP`, `STL_CFG_PMP`, `STL_CFG_BITMANIP` and, for RV32BFull,
`STL_CFG_BITMANIP_FULL`. Five tests depend on it. `stl_zc` tests Zcb and Zcmp,
`stl_pmp` the PMP, `stl_bitmanip` bit manipulation, and none of them is there
without what it tests.
`stl_decode` and `stl_trap` expect a trap where the core has no instruction or
no register, and leave out those that this core has. With a PMP, user mode may
do nothing until an entry allows it, so `stl_trap` opens entry 0 for its
user-mode part.

The other tests are the same code in every configuration. The signature of
`stl_csr` differs nevertheless: it measures how many cycles a multiplication
takes, it reads `minstret` while it counts, which comes out one higher with a
write-back stage, and `misa` says whether the core has bit manipulation.

## Memory

Besides the usual `.text` and `.rodata`, the library has two sections of its
own, and the linker script of the system has to place them.

| section | holds | size | where |
| --- | --- | --- | --- |
| `.stl_data` | every word the tests write: the registers they put aside, the words `stl_loadstore` works on, the flow counter | 200 bytes; 168 more with Zcb or Zcmp, 132 more with a PMP | anywhere in RAM; needs no initial value |
| `.stl_far` | a little code of `stl_branch`, four constants of `stl_loadstore`; read, never written | 184 bytes; 8 more with a PMP | with the code, as far from the rest of the library as the memory allows |

The tests do not use the stack, and write nowhere else.

`.stl_far` is there for the high bits of an address. The rest of the library
sits together, so those bits never change while it runs. A jump to `.stl_far`
and back changes them in the program counter; a load of a constant from there
changes them in the data address. The further away the section is, the more
bits that reaches: best where each address bit that can differ at all is the
other way round, which in a memory with the library at its start is the end.
There is no limit to the distance.

It is a part of the program like `.text`: whatever puts the code into memory
puts this section there as well, and nothing more is asked of the system. One
thing to know if that is the core itself, copying the program into RAM when it
starts: a core with a stuck address bit copies the constants to the wrong
place and reads them back from the same wrong place, so the loads no longer
say anything about the data address. The test passes all the same.

Where the two sections are does not change a signature. The library passes
with `.stl_far` right behind the rest, too; it then says nothing about those
address bits.

`sw/common/link.ld` is the layout on the testbench, which has one RAM of 1 MiB
for everything:

```
0x0010_0000  +--------------------------+
             | .vectors                 |  start-up code's vector table
0x0010_0100  | .text                    |  start-up code, main, the tests
             | .rodata                  |  operand tables
             | .data, .bss              |  of the program around the library
             | .stl_data      200 bytes |  all the tests write to, in `small`
             +--------------------------+
             |                          |
             | free                     |  one piece
             |                          |
             | stack, growing down      |
0x001f_ff00  +--------------------------+  _stack_top
             | .stl_far       256 bytes |  reserved; 184 used
0x0020_0000  +--------------------------+
```

The rest of the library is in the first 64 KiB, where address bits 19 to 16 are
0 (with bit manipulation the last kilobytes are behind it); in `.stl_far` bits
19 to 8 are 1. Bit 20 and above are the same everywhere in this RAM, and no
placement changes that.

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

The 16-bit forms of these instructions come last: `c.addi`, `c.li`, `c.lui`,
`c.slli`, `c.srli`, `c.srai`, `c.andi`, `c.sub`, `c.xor`, `c.or`, `c.and`,
`c.mv`, `c.add`, `c.addi4spn` and `c.addi16sp`. They are there for the decoder
that expands a 16-bit instruction, not for the ALU, so each gets a few
operands only, chosen to have every bit of its immediate and of its register
numbers at 0 and at 1. The 16-bit loads, stores, jumps and branches are in
`stl_loadstore` and `stl_branch`, `c.ebreak` is in `stl_trap`. A fault in the
logic that expands an instruction is inside a `case` statement of the RTL and
has no signal of its own, so what these instructions detect shows in a
gate-level campaign rather than in the one on the RTL.

**`stl_muldiv`** runs the four multiplications over pairs from the same table.
A division takes some forty cycles, so the four divisions get fewer pairs,
picked for what the divider is made of: a walking one as dividend and as
divisor, all-ones and alternating dividends, division by zero and the signed
overflow.

**`stl_csr`** has four parts. The registers that hold a constant in this
configuration are read, the writable ones after an attempt to write them. The
registers that hold state get patterns through each of the six CSR
instructions and are read back; `mscratch`, which has all 32 bits, also gets
every combination of a held bit and an operand bit through the set and the
clear form. The two counters are stopped, written and read, and then made to
count from 2^k - 1 for every k, which carries through exactly k bits. Last,
every register that holds state is filled with ones; the registers that read
0 are read then, and each of the others while it alone holds 0. A read that
returns something of a register it was not for shows there.

`minstret` counts instructions, so it is read while it counts. An
instruction that writes a counter next to it is counted like any other.

`mcycle` counts cycles, and how long an instruction takes is not the same in
every system: a fetch waits for the memory. What does not depend on the
memory is an instruction the core has fetched already. The test puts three
divisions in front of the instructions it times. They take over a hundred
cycles, in which the core fetches the next three words and holds them; the
instructions in those words then follow one another without a fetch in
between. The counter is let go by the first and stopped by the last of them,
so it counts for exactly one cycle, or for the cycles of the one instruction
in between. That is how the carries of `mcycle` are tested, and it is a
measurement as well: an addition, the four multiplications, three divisions, a
branch that is not taken and register writes of both kinds, those the core
starts over after and those it does not, each have to take the number of
cycles they take in a fault-free core. The test assumes that a fetch takes
fewer than 32 cycles, and that its code starts at a multiple of four, which
the file sees to.

**`stl_trap`** raises every exception the core can raise by itself, in machine
mode and in user mode, and the bus errors if the system has an address for
them. It takes over the trap vector for this. Its handler folds in the cause,
the trap value, the status register, and the difference between the saved
address and the address of the instruction that was meant to trap, and returns
behind that instruction. The bus errors are raised at every byte of the word
at each address, and by loads that go on into the next word. Around them are
traps that record no value, and accesses by instructions that are ones nearly
throughout: what the core records for a trap is that trap's alone.

**`stl_irq`** raises the core's interrupts through the register named in
`stl_config.h` and takes them with a handler of its own: each one alone, all
at once in the order of their priority, with and without their enable bits,
in user mode, as the wake-up of `wfi`, and the non-maskable one with what its
return restores. Inside the handler of the non-maskable interrupt `mepc`,
`mcause` and `mstatus` are written and read back: the core holds their former
values aside then, and none of that may show in what is written. The handler
folds in which vector was entered, the cause, the status register, and whether
the interrupt was taken at the instruction after the one that enabled it.

**`stl_loadstore`** works on a few words of its own: patterns written and read
back, stores and loads of every width at each of the four byte offsets, which
includes the accesses that cross a word boundary, offsets with every bit of
the immediate at 0 and at 1, and the 16-bit forms with offsets up to their
largest. For the high bits of the address it loads constants from `.stl_far`,
some of them across a word boundary. A word written and read back would
not do there: a wrong address bit sends both accesses to the same wrong place.

**`stl_branch`** is about where the program goes: `jal` and `jalr` forwards
and backwards and the return addresses they leave, every conditional branch
taken and not taken, the 16-bit jumps and branches, 32-bit instructions that
start in the middle of a word, and jumps to the code in `.stl_far` and back.
The signature gets a number for every place the program passes.

**`stl_decode`** is about what the decoder refuses. A test of the valid
instructions shows that each of them is recognised; it does not show that
nothing else is. This test executes some six hundred encodings that are not
instructions of the configuration, each one bit or one field away from one
that is: the major opcodes RV32IMC does not use, function codes that an
opcode does not have, the privileged instructions with a wrong bit, the
addresses next to every control and status register, and the 16-bit
encodings that are reserved. With bit manipulation, the neighbours of its
instructions come on top. Each must raise an illegal-instruction
exception. The handler folds in the cause, the trap value, which is the
encoding itself, and the distance from the trap before, which says that
every encoding trapped and none was skipped. `fence` and `fence.i`, which
are valid and do nothing here, follow, and a row of trapping instructions
over which `minstret` must not count. The test takes over the trap vector
like `stl_trap` does.

**`stl_zc`** tests the 16-bit instructions of Zcb and Zcmp, each if the core
has it. Those of Zcb are short forms of others and are treated like the 16-bit
forms in `stl_alu`: a few operands each. One of Zcmp is carried out as a row
of instructions that the decoder makes one after the other. `cm.push` and
`cm.pop` run with every list of registers and every adjustment of the stack
pointer, which points into the test's own data meanwhile; everything a push
could have written and every register a pop could have loaded goes into the
signature. `cm.popret` and `cm.popretz` return to an address that was pushed,
and `cm.mvsa01` and `cm.mva01s` move to and from every register they can name.
The decoder has to stay at a step for as long as the one before is not done.
That is brought about with a stack pointer that is not aligned, which makes
two accesses of every store and load, and with moves behind a division or a
load they have to wait for. What happens when the first access of a push or a
pop traps is in `stl_trap`.

**`stl_pmp`** tests physical memory protection, if the core has it, with 16
entries. The PMP looks at three addresses: that of a load or store, that of the
instruction being fetched, and that of the second half of an instruction that
goes on into the next word. Every entry has comparators of its own for each of
the three. So the test asks three times over, with every entry: ranges that end
or begin right next to the address, one for each of its bits; regions that
differ from it in a single bit, of every size; every permission, in user mode
and, with the lock bit, in machine mode; and which of several entries that match
decides. It does so at two places, one next to the code and one in `.stl_far`,
as a comparator sees a fault in an address bit only where the bit has the other
value. Where a refusal is expected of every entry, one access asks all 16 at
once; where one entry has to allow, each is asked alone. Accesses of which one
half is allowed follow, and every register of the PMP holds a value of its own
once.

The test can run when the system starts and while the application runs. It puts
the whole PMP aside and back; [assumptions.md](assumptions.md#the-system-around-stl_trap-stl_irq-stl_csr-and-stl_pmp)
has what that asks of the application.

**`stl_bitmanip`** tests bit manipulation, if the core has it: Zba, Zbb and
Zbs, and with RV32BFull also Zbc, Zbkb and Zbkx. Every instruction runs over
the same 102 pairs of operands. The first 78 are the table of `stl_alu`, each
entry with the next one. The other 24 are irregular values that a fault
simulation of the ALU's netlist picked, since what the table leaves are faults
that need several bits at once: in the XOR trees of the carry-less
multiplication and in the crossbar behind `xperm4` and `xperm8`. Many of their
second operands hold small numbers in each nibble or byte, so that the crossbar
picks something rather than returning 0. The forms with the second operand in
the instruction follow, for the decoder, with the shifts of RV32I among them:
some constants differ in one or two bits from the code of an instruction with
one operand, `rori` by 7 from `orc.b` for one.

## Size and run time

Cycles on the testbench, on a fault-free core, with no bus waits:

| test | code, bytes | `small` | `maxperf` | `maxperf-pmp` | `-bmbalanced` | `-bmfull` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `stl_regfile` | 11,736 | 3,072 | 3,021 | 3,021 | 3,021 | 3,021 |
| `stl_alu` | 2,228 | 60,732 | 57,602 | 57,602 | 57,602 | 57,602 |
| `stl_muldiv` | 708 | 42,716 | 37,817 | 37,817 | 37,817 | 37,817 |
| `stl_csr` | 8,056 | 25,653 | 25,502 | 25,502 | 25,502 | 25,502 |
| `stl_trap` | 5,376 | 5,073 | 5,522 | 5,378 | 5,378 | 5,378 |
| `stl_irq` | 2,304 | 4,074 | 3,919 | 3,919 | 3,919 | 3,919 |
| `stl_loadstore` | 5,964 | 2,053 | 1,659 | 1,659 | 1,659 | 1,659 |
| `stl_branch` | 2,408 | 564 | 537 | 537 | 537 | 537 |
| `stl_decode` | 3,584 | 18,118 | 18,850 | 18,730 | 19,900 | 19,600 |
| `stl_zc` | 7,272 | - | 22,753 | 22,753 | 22,843 | 22,843 |
| `stl_pmp` | 13,312 | - | - | 159,181 | 159,548 | 159,915 |
| `stl_bitmanip` | 2,144 | - | - | - | 16,541 | 22,661 |
| the whole run | | 162,066 | 177,191 | 336,108 | 354,267 | 360,454 |

The last two columns are `maxperf-pmp-bmbalanced` and `maxperf-pmp-bmfull`. The
code is that in `maxperf-pmp`, for `stl_bitmanip` that in `maxperf-pmp-bmfull`,
with the vector tables and their alignment; in the other configurations a test
differs by up to 336 bytes.

## The check of the library

`sw/stl_check/` is a program that checks the library; it is not part of it and
nothing of it goes into a system. It calls every test twice, the second time
with every bit of the caller's state the other way round and with the tests in
the opposite order, and around each call it

- fills `.stl_data` with a pattern, so that a test cannot rely on what was
  there, on start-up code or on a test before it;
- gives the callee-saved registers, `gp` and `tp` values of their own, and
  `mstatus`, `mie`, `mtvec`, `mscratch`, `mepc`, `mcause`, `mtval`,
  `mcounteren`, `mcountinhibit` and the two counters as well;
- has the testbench report every write to the RAM outside `.stl_data` (the
  write guard in [flow.md](flow.md#the-control-block)), which covers the
  stack;
- compares afterwards: those registers, `sp`, the control and status
  registers with `cpuctrlsts` and `mip` (and all of a PMP), the flow
  counter, and the result, which has to be a pass whatever state the caller
  was in.

The counters are compared exactly in the round that has them stopped. In the
other they run, and must have gone forward by no more than a test can take.

`make golden` runs it after the library itself, with and without bus waits. A
difference ends the run as a failure, and its `signature` says where:
`test << 16 | round << 8 | item`, the items being listed at the top of
`stl_check.S`. A line `STL GUARD` names an address a test should not have
written to.

The directory also has `alternate_layout.ld`, the linker script of the second
layout that `make golden` runs the library in (see
[The expected signatures](#the-expected-signatures)). Like the program, it is
for the check alone.
