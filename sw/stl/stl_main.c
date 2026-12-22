// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Runs the library on the testbench: every part of every test in turn,
// stopping at the first one that does not pass. This is also an example of
// calling the parts.
//
// The testbench is told which part is about to run and what it returned, so
// the log of a run shows where a fault was caught, whether the part returned
// a mismatch, trapped or never came back.

#include "stl.h"
#include "stl_config.h"
#include "stl_tb.h"

// The library knows nothing of the testbench but what stl_config.h says.
_Static_assert(STL_CFG_IRQ_REG == STL_CTRL_BASE + STL_REG_IRQ, "stl_config.h");
_Static_assert(STL_CFG_IRQ_LATER_REG == STL_CTRL_BASE + STL_REG_IRQ_LATER, "stl_config.h");

struct stl_part {
  uint32_t id;
  uint32_t flow_step;
  uint32_t (*run)(void);
};

#define ENTRY(TEST, test, n) \
  {STL_PART(TEST, n), STL_FLOW_STEP(STL_PART(TEST, n)), stl_##test##_##n},

static const struct stl_part parts[] = {STL_PARTS(ENTRY)};

#define NUM_PARTS (sizeof(parts) / sizeof(parts[0]))

int main(void) {
  stl_reg_write(STL_REG_STATUS, STL_STATUS_INJECT_START);

#ifdef STL_GENERATE_EXPECTED
  // Built to find the expected values (`make expected`): the parts return
  // their signatures as they are. Report them all.
  uint32_t flow = 0;
  for (unsigned i = 0; i < NUM_PARTS; i++) {
    uint32_t before = stl_flow;
    stl_reg_write(STL_REG_TEST_ID, parts[i].id);
    stl_reg_write(STL_REG_TEST_SIG, parts[i].run());
    flow |= (stl_flow - before) ^ parts[i].flow_step;
  }
  stl_reg_write(STL_REG_SIGNATURE, flow);
  stl_reg_write(STL_REG_STATUS, flow ? STL_STATUS_FAIL : STL_STATUS_PASS);
#else
  for (unsigned i = 0; i < NUM_PARTS; i++) {
    stl_reg_write(STL_REG_TEST_ID, parts[i].id);
    uint32_t result = stl_run(parts[i].run, parts[i].flow_step);
    stl_reg_write(STL_REG_TEST_SIG, result);
    if (result != STL_PASS) {
      stl_reg_write(STL_REG_SIGNATURE, result);
      stl_reg_write(STL_REG_STATUS, STL_STATUS_FAIL);  // ends the run
      return 1;
    }
  }
  stl_reg_write(STL_REG_SIGNATURE, STL_PASS);
  stl_reg_write(STL_REG_STATUS, STL_STATUS_PASS);
#endif
  return 0;
}
