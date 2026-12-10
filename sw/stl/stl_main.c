// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Scheduler: runs every test routine, compares its signature with the one a
// fault-free core produces, and reports the outcome.

#include "stl_tb.h"

uint32_t stl_regfile(void);
uint32_t stl_alu(void);

struct stl_test {
  uint32_t id;
  uint32_t (*run)(void);
};

static const struct stl_test tests[] = {
    {1, stl_regfile},
    {2, stl_alu},
};

#define NUM_TESTS (sizeof(tests) / sizeof(tests[0]))

// static const uint32_t stl_expected[NUM_TESTS], in the order of tests[].
// Generated from a fault-free run; see `make golden`.
#include "stl_expected.h"

int main(void) {
  uint32_t all = 0;
  uint32_t failed = 0;

  stl_reg_write(STL_REG_STATUS, STL_STATUS_INJECT_START);

  for (unsigned i = 0; i < NUM_TESTS; i++) {
    uint32_t sig = tests[i].run();
    stl_reg_write(STL_REG_TEST_ID, tests[i].id);
    stl_reg_write(STL_REG_TEST_SIG, sig);
    failed |= sig ^ stl_expected[i];
    all = ((all << 1) | (all >> 31)) ^ sig;
  }

  stl_reg_write(STL_REG_SIGNATURE, all);
  stl_reg_write(STL_REG_STATUS, failed ? STL_STATUS_FAIL : STL_STATUS_PASS);
  return 0;
}
