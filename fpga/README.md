# The library on an FPGA

**English** | [繁體中文](README.zh-TW.md)

This runs the software test library on real hardware: a Digilent Cmod A7-35T
with Ibex on it. Everywhere else in this repository the library runs in a
simulator. Here a board runs every part, and prints through its USB UART what
each one returned.

What it is for: the signatures in `stl_expected.h` were found in simulation.
On the board they have to come out the same, with the file as it is.

## The system

`rtl/stl_fpga_soc.sv` is what `tb/stl_tb.sv` is, made of things that can be
built. The core is the testbench's, `tb/stl_core.sv` with the configuration
`small`, so `stl/config/small/stl_config.h` describes this system too.

| address | |
| --- | --- |
| `0x0002_0000` - `0x0002_0fff` | control block |
| `0x0010_0000` - `0x0010_efff` | RAM, the first 60 KiB of it |
| `0x001f_f000` - `0x001f_ffff` | RAM, the last 4 KiB of it |
| anywhere else | bus error |

The testbench has 1 MiB of RAM. Its linker script puts the program at the
bottom, and the stack and the library's `.stl_far` at the very top. The FPGA
has block RAM for a fraction of that, so the RAM here is 64 KiB, and its last
4 KiB are seen where the top of the 1 MiB would be. The program is linked with
the testbench's own `sw/common/link.ld`, and the library is at the addresses it
has there.

The control block has the registers of the testbench's
([doc/flow.md](../doc/flow.md#the-control-block)), with these differences:

| offset | register | |
| --- | --- | --- |
| `0x00` | `CHAR_OUT` | the byte is sent through the UART; the write waits until the UART is free |
| `0x14` | `STATUS` | kept, and shown on the LEDs |
| `0x30` | `BUS_WAIT` | new. A write of a seed that is not 0 makes the memory hold back its grants in a part of the cycles, as `+bus_wait=<seed>` does on the testbench; 0 ends it |
| `0x34` | `PART_CYCLES` | new, read only. The clock cycles from the last write to `TEST_ID` to the last write to `TEST_SIG` |
| `0x08`, `0x28`, `0x2c` | `SIM_CTRL`, the write guard | do nothing |

The clock is the board's 12 MHz oscillator, with nothing in between. The core
would run several times faster; this leaves the timing with a wide margin.

## The program

`sw/stl_fpga_main.c` goes through all 26 parts four times: once with a memory
that answers at once, and three times with wait cycles, a different seed each
time. Every part has to return 0 every time, because a signature must not
depend on how long the memory takes. The cycles do depend on it, and show that
the waits were there.

For every part it prints one line: the name, the number, what the part
returned (the signature XORed with the expected value, so 0 is a pass), the
cycles it took and `PASS` or `FAIL`. It does not stop at a part that fails.
[`expected_uart.txt`](expected_uart.txt) is the whole text, 106 lines:

```
ibex-stl: 26 parts, 4 runs

run 1: the memory answers at once
stl_regfile_0    id 0x0100  result 0x00000000  cycles   3000  PASS
stl_alu_0        id 0x0200  result 0x00000000  cycles   4703  PASS
...
run 1: 0 failed, 82881 cycles

run 2: the memory makes the core wait, seed 1
stl_regfile_0    id 0x0100  result 0x00000000  cycles   3968  PASS
...
RESULT: PASS, 0 of 104 failed
```

The system has no input but the clock and the reset, so the board sends this
text character for character, the cycles included. A trap that no part asked
for prints `TRAP` with `mcause`, `mepc` and `mtval`, and then `RESULT: FAIL`.

The cycles of the first run are those of the table in
[doc/library.md](../doc/library.md#size-and-run-time) less 3: there it is the
time between two reports, here the time of the part alone. `stl_alu_0` and
`_1` take 4,703, for the reason given below that table: the program is another
one, and their code starts in the other half of a word.

## On the board

| | |
| --- | --- |
| UART | 115200 baud, 8 data bits, no parity, 1 stop bit, no flow control |
| BTN0 | reset: the program runs again |
| LD1 | on when the program has finished and all parts passed |
| LD2 | blinks about once in 1.4 s whenever the FPGA is configured |
| LD0, the RGB one | blue while the program runs, green when all parts passed, red when one did not or the program trapped |

One run of the program takes 0.7 s, nearly all of it waiting for the UART. The
program starts as soon as the FPGA is configured, which may be before the
terminal is open: press BTN0 to see the text again.

To load the bitstream into the FPGA with
[openFPGALoader](https://github.com/trabucayre/openFPGALoader), where it stays
until the power goes:

```sh
openFPGALoader -b cmoda7_35t stl_fpga_cmod_a7.bit
```

With `-f` it goes into the board's flash and is loaded at every power-up.

## Building

Everything is built from this directory. `IBEX_ROOT`, `BUILD` and the tools
are those of the Makefile one level up, and `../local.mk` is read here too.
What is built goes to `$(BUILD)/fpga`.

```sh
make sw        # the program, as the contents of the block RAM
make sim       # the board in Verilator; its UART must send expected_uart.txt
make package   # all that Vivado needs, in $(BUILD)/fpga/package
make bit       # the bitstream, with the open-source flow
make sim-netlist   # the netlist of that flow in Verilator, like make sim
```

`make sim` simulates the board from its pins, `rtl/stl_fpga_cmod_a7.sv` with a
UART receiver on the other end, twice: after configuration, and after a press
of BTN0, when the RAM holds what the first run left in it. Both have to send
`expected_uart.txt`. After a change to the library or the program,
`make expected-uart` writes that file again.

### With Vivado

`make package` writes a directory with the sources of the system, those of
Ibex it uses, the program, the constraints and `build.tcl`. It needs nothing
else, so it can be taken to another machine. There:

```sh
vivado -mode batch -source build.tcl
```

The bitstream is `output/stl_fpga_cmod_a7.bit`, next to the reports on timing
and utilisation. The script fails if the timing is not met or the program did
not get into the block RAM.

### With the open-source flow

`make bit` needs Yosys with the slang frontend (the OSS CAD Suite has both),
nextpnr with the `xilinx` architecture and its database of the part, and the
tools and database of Project X-Ray;
[openXC7](https://github.com/openXC7) packages the last three. Their paths go
into `../local.mk`:

```make
YOSYS         := $(HOME)/oss-cad-suite/bin/yosys
NEXTPNR       := <openXC7>/bin/nextpnr-himbaechel
CHIPDB        := <where it was built>/chipdb-xc7a50t.bin
PRJXRAY_DB    := <prjxray-db>/artix7
FASM2FRAMES   := <prjxray>/bin/fasm2frames
XC7FRAMES2BIT := <prjxray>/bin/xc7frames2bit
```

The XC7A35T is the die of the XC7A50T, and nextpnr uses that one's database.

Two things are different from the simulation in both flows, because an FPGA
wants them so. The core's clock gate is lowRISC's for Xilinx parts, a clock
buffer with an enable (`prim_xilinx`), where the simulation has the generic
latch and gate. And the register file is still the one made of flops, as the
configuration says, not Ibex's FPGA variant.

In the open-source flow the buffer of the gated clock is moved after
synthesis: Yosys puts it behind the main clock buffer, and `make bit`
connects it to the pin next to the main one, so that the two clocks arrive
at the same time.

## What has been checked

- In simulation, `make sim`: all 104 results are 0 with the `stl_expected.h`
  of the repository, after configuration and after BTN0, and the text is the
  same both times.
- The open-source flow, `make bit`. The netlist Yosys wrote sends the same
  text in simulation (`make sim-netlist`, with the cells of
  `sim/xilinx_cells.v`). nextpnr reports the timing as met: the longest path
  takes 17 ns of the 83 ns a cycle has, and no path is too short. The design
  takes 5,812 of the 20,800 LUTs, 2,173 flops and 16 of the 50 block RAMs.
  Read back with Project X-Ray, the bitstream is the configuration nextpnr
  wrote, bit for bit. Nothing else checks the placement and routing, and the
  delays nextpnr works with for this part are its own, not Xilinx's.
- The Vivado flow: the sources of the package, in the order `build.tcl` reads
  them, are read without an error by Verilator and by slang. `build.tcl`
  itself has not been run.
- **Nothing has been run on a board yet.** Whoever does it first should
  compare the terminal's text with `expected_uart.txt`.
