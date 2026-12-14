// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The testbench's control block: where it is, its registers, and the values
// the status register takes.
//
// This is the one definition of the interface between a program and the
// testbench. Programs get it through stl_tb.h, start-up code and the
// simulation driver (tb/main.cpp) include it directly, so it holds nothing
// but #defines. tb/stl_tb.sv decodes the address range and has to agree with
// STL_CTRL_BASE and STL_CTRL_SIZE.
//
// Every write to the control block is handed to the simulation driver; a read
// returns 0.

#ifndef STL_REGS_H_
#define STL_REGS_H_

#define STL_CTRL_BASE 0x00020000
#define STL_CTRL_SIZE 0x00001000

// Registers, as offsets from STL_CTRL_BASE.
#define STL_REG_CHAR_OUT 0x00   // low byte is printed
#define STL_REG_SIM_CTRL 0x08   // bit 0: stop the simulation
#define STL_REG_SIGNATURE 0x10  // the program's result word
#define STL_REG_STATUS 0x14     // one of the values below
#define STL_REG_TEST_ID 0x18    // the test the next result belongs to
#define STL_REG_TEST_SIG 0x1c   // result of that test; logged by the testbench
#define STL_REG_IRQ 0x20        // the core's interrupt inputs, from the next cycle on
#define STL_REG_IRQ_LATER 0x24  // the same, but STL_IRQ_LATER_CYCLES cycles from now
#define STL_REG_GUARD_LO 0x28   // the write guard, below: first address that may be written
#define STL_REG_GUARD_HI 0x2c   // the address after the last; 0 switches the guard off

// Bits of STL_REG_IRQ and STL_REG_IRQ_LATER. An input is high for as long as
// its bit is set. The bits are where the interrupt has its bit in mip and
// mie, and the non-maskable interrupt, which has none, is bit 31.
#define STL_IRQ_SOFTWARE (1 << 3)
#define STL_IRQ_TIMER (1 << 7)
#define STL_IRQ_EXTERNAL (1 << 11)
#define STL_IRQ_FAST(n) (1 << (16 + (n)))  // n = 0..14
#define STL_IRQ_NM (1 << 31)
#define STL_IRQ_LATER_CYCLES 64

// The write guard. While STL_REG_GUARD_HI is not 0, the testbench reports
// every write to the RAM that is not inside [STL_REG_GUARD_LO,
// STL_REG_GUARD_HI) with a line `STL GUARD`. The run goes on. It is how the
// check of the library (sw/stl_check) finds a test that writes to memory that
// is not its own.

// Values of STL_REG_STATUS. Any other value ends the run without a result.
//
// The program that reports the result runs on the core that has the fault.
// The values are therefore far apart: they spell their names in ASCII, and
// any two differ in at least 8 bits. With 2 for a pass and 3 for a failure,
// one stuck bit on the way to the bus turned a failure into a pass. The
// testbench takes a word that is one bit away from a value to be that value.
#define STL_STATUS_INJECT_START 0x494e4a54  // "INJT": the fault may be injected from here on
#define STL_STATUS_PASS 0x50415353          // "PASS": self-check passed; ends the run
#define STL_STATUS_FAIL 0x4641494c          // "FAIL": self-check found a mismatch; ends the run
#define STL_STATUS_TRAP 0x54524150          // "TRAP": unexpected trap, signature = mcause; ends

#endif  // STL_REGS_H_
