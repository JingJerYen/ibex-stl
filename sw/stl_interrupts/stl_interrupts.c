// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// A check of the library, not a part of it: can the application have its
// interrupts on between two parts?
//
// The program has an interrupt enabled throughout, and has the testbench raise
// it while a part runs, a few cycles after the start. stl_run() holds it off:
// it must be taken once, after the part is done, and the part must pass as if
// nothing had been pending. The interrupt test raises interrupts itself and
// wants no other one pending, so it runs without this one.
//
// `make golden` runs this and wants a pass. A failure ends the run with the
// number of the part as the signature.

#include "stl.h"
#include "stl_config.h"
#include "stl_tb.h"

struct stl_part {
  uint32_t id;
  uint32_t flow_step;
  uint32_t (*run)(void);
};

#define ENTRY(TEST, test, n) \
  {STL_PART(TEST, n), STL_FLOW_STEP(STL_PART(TEST, n)), stl_##test##_##n},

static const struct stl_part parts[] = {STL_PARTS(ENTRY)};

#define NUM_PARTS (sizeof(parts) / sizeof(parts[0]))

static uint32_t (*volatile part)(void);  // the one that is run
static volatile uint32_t running;        // while it does
static volatile uint32_t taken;          // interrupts so far
static volatile uint32_t taken_early;    // those in the middle of a part

extern const uint32_t vectors[];

static inline uint32_t read_mip(void) {
  uint32_t mip;
  __asm__ volatile("csrr %0, mip" : "=r"(mip));
  return mip;
}

// Entry 7 of vectors.S.
__attribute__((interrupt)) void on_timer(void) {
  taken++;
  taken_early += running;
  stl_reg_write(STL_REG_IRQ, 0);
  while (read_mip() & STL_IRQ_TIMER) {
  }
}

// What stl_run() calls: the part, with a note that it is running.
static uint32_t run_part(void) {
  running = 1;
  uint32_t result = part();
  running = 0;
  return result;
}

int main(void) {
  stl_reg_write(STL_REG_STATUS, STL_STATUS_INJECT_START);
  __asm__ volatile("csrw mtvec, %0" : : "r"(vectors));
  __asm__ volatile("csrw mie, %0" : : "r"(STL_IRQ_TIMER));
  __asm__ volatile("csrsi mstatus, 8" : : : "memory");

  for (unsigned i = 0; i < NUM_PARTS; i++) {
    uint32_t raise = parts[i].id >> 8 != STL_ID_IRQ;
    uint32_t before = taken;
    part = parts[i].run;
    stl_reg_write(STL_REG_TEST_ID, parts[i].id);
    if (raise) stl_reg_write(STL_REG_IRQ_LATER, STL_IRQ_TIMER);
    uint32_t result = stl_run(run_part, parts[i].flow_step);
    uint32_t count = taken - before;
    stl_reg_write(STL_REG_TEST_SIG, result);
    if (result != STL_PASS || count != raise || taken_early) {
      stl_reg_write(STL_REG_SIGNATURE, parts[i].id);
      stl_reg_write(STL_REG_STATUS, STL_STATUS_FAIL);  // ends the run
      return 1;
    }
  }
  stl_reg_write(STL_REG_SIGNATURE, STL_PASS);
  stl_reg_write(STL_REG_STATUS, STL_STATUS_PASS);
  return 0;
}
