// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Runs the library on the FPGA system and says through the UART what every
// part returned and how many clock cycles it took.
//
// It goes through all parts several times: first with a memory that answers
// at once, then with one that makes the core wait, differently each time.
// Every part has to return STL_PASS every time: a signature does not depend
// on how long the memory takes. The cycles do, and show that the waits were
// there.
//
// Unlike sw/stl, this does not stop at the first part that fails.
//
// The program has no initialised data that it writes to: it is in the RAM
// from the start and is run again by a reset, with nothing loading it anew.

#include "stl.h"
#include "stl_config.h"
#include "stl_fpga.h"

// The library knows nothing of the system but what stl_config.h says.
_Static_assert(STL_CFG_IRQ_REG == STL_CTRL_BASE + STL_REG_IRQ, "stl_config.h");
_Static_assert(STL_CFG_IRQ_LATER_REG == STL_CTRL_BASE + STL_REG_IRQ_LATER, "stl_config.h");

struct stl_part {
  uint32_t id;
  uint32_t flow_step;
  uint32_t (*run)(void);
  const char *name;
};

#define ENTRY(TEST, test, n) \
  {STL_PART(TEST, n), STL_FLOW_STEP(STL_PART(TEST, n)), stl_##test##_##n, "stl_" #test "_" #n},

static const struct stl_part parts[] = {STL_PARTS(ENTRY)};

#define NUM_PARTS (sizeof(parts) / sizeof(parts[0]))

// The seeds of the wait cycles, one run each; 0 is no wait cycles. The others
// are those `make golden` uses on the testbench.
static const uint32_t bus_wait_seeds[] = {0, 1, 9, 31337};

#define NUM_RUNS (sizeof(bus_wait_seeds) / sizeof(bus_wait_seeds[0]))

static void put_str(const char *s) {
  while (*s) stl_putc(*s++);
}

static void put_line(const char *s) {
  put_str(s);
  put_str("\r\n");
}

static void put_hex(uint32_t value, unsigned digits) {
  put_str("0x");
  while (digits--) stl_putc("0123456789abcdef"[(value >> (4 * digits)) & 0xf]);
}

// In decimal, right-aligned in `width` characters.
static void put_dec(uint32_t value, unsigned width) {
  char digits[10];
  unsigned n = 0;
  do {
    digits[n++] = '0' + value % 10;
    value /= 10;
  } while (value);
  for (unsigned i = n; i < width; i++) stl_putc(' ');
  while (n) stl_putc(digits[--n]);
}

// From start.S: a trap that no part of the library asked for.
void stl_fpga_trap(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
  stl_reg_write(STL_REG_BUS_WAIT, 0);
  put_str("\r\nTRAP mcause ");
  put_hex(mcause, 8);
  put_str(" mepc ");
  put_hex(mepc, 8);
  put_str(" mtval ");
  put_hex(mtval, 8);
  put_line("");
  put_line("RESULT: FAIL");
  stl_reg_write(STL_REG_SIGNATURE, mcause);
  stl_reg_write(STL_REG_STATUS, STL_STATUS_TRAP);
  for (;;) {
  }
}

int main(void) {
  unsigned failed = 0;

  put_line("");
  put_str("ibex-stl: ");
  put_dec(NUM_PARTS, 0);
  put_str(" parts, ");
  put_dec(NUM_RUNS, 0);
  put_line(" runs");

  for (unsigned run = 0; run < NUM_RUNS; run++) {
    uint32_t seed = bus_wait_seeds[run];
    uint32_t cycles = 0;
    unsigned failed_before = failed;

    put_line("");
    put_str("run ");
    put_dec(run + 1, 0);
    if (seed) {
      put_str(": the memory makes the core wait, seed ");
      put_dec(seed, 0);
      put_line("");
    } else {
      put_line(": the memory answers at once");
    }

    for (unsigned i = 0; i < NUM_PARTS; i++) {
      stl_reg_write(STL_REG_BUS_WAIT, seed);
      stl_reg_write(STL_REG_TEST_ID, parts[i].id);
      uint32_t result = stl_run(parts[i].run, parts[i].flow_step);
      stl_reg_write(STL_REG_TEST_SIG, result);
      stl_reg_write(STL_REG_BUS_WAIT, 0);
      uint32_t part_cycles = stl_reg_read(STL_REG_PART_CYCLES);
      cycles += part_cycles;
      if (result != STL_PASS) failed++;

      unsigned n = 0;
      while (parts[i].name[n]) stl_putc(parts[i].name[n++]);
      while (n++ < 16) stl_putc(' ');
      put_str(" id ");
      put_hex(parts[i].id, 4);
      put_str("  result ");
      put_hex(result, 8);
      put_str("  cycles ");
      put_dec(part_cycles, 6);
      put_line(result == STL_PASS ? "  PASS" : "  FAIL");
    }

    put_str("run ");
    put_dec(run + 1, 0);
    put_str(": ");
    put_dec(failed - failed_before, 0);
    put_str(" failed, ");
    put_dec(cycles, 0);
    put_line(" cycles");
  }

  put_line("");
  put_str("RESULT: ");
  put_str(failed ? "FAIL, " : "PASS, ");
  put_dec(failed, 0);
  put_str(" of ");
  put_dec(NUM_PARTS * NUM_RUNS, 0);
  put_line(" failed");

  stl_reg_write(STL_REG_SIGNATURE, failed);
  stl_reg_write(STL_REG_STATUS, failed ? STL_STATUS_FAIL : STL_STATUS_PASS);
  for (;;) {
  }
}
