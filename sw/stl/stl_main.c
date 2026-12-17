// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Runs the library on the testbench: every test in turn, stopping at the
// first one that does not pass. This is also an example of calling the tests.
//
// The testbench is told which test is about to run and what it returned, so
// the log of a run shows where a fault was caught, whether the test returned
// a mismatch, trapped or never came back.

#include "stl.h"
#include "stl_config.h"
#include "stl_tb.h"

// The library knows nothing of the testbench but what stl_config.h says.
_Static_assert(STL_CFG_IRQ_REG == STL_CTRL_BASE + STL_REG_IRQ, "stl_config.h");
_Static_assert(STL_CFG_IRQ_LATER_REG == STL_CTRL_BASE + STL_REG_IRQ_LATER, "stl_config.h");

struct stl_test {
  uint32_t id;
  uint32_t flow_step;
  uint32_t (*run)(void);
};

static const struct stl_test tests[] = {
    {STL_ID_REGFILE, STL_FLOW_STEP(STL_ID_REGFILE), stl_regfile},
    {STL_ID_ALU, STL_FLOW_STEP(STL_ID_ALU), stl_alu},
    {STL_ID_MULDIV, STL_FLOW_STEP(STL_ID_MULDIV), stl_muldiv},
    {STL_ID_CSR, STL_FLOW_STEP(STL_ID_CSR), stl_csr},
    {STL_ID_TRAP, STL_FLOW_STEP(STL_ID_TRAP), stl_trap},
    {STL_ID_IRQ, STL_FLOW_STEP(STL_ID_IRQ), stl_irq},
    {STL_ID_LOADSTORE, STL_FLOW_STEP(STL_ID_LOADSTORE), stl_loadstore},
    {STL_ID_BRANCH, STL_FLOW_STEP(STL_ID_BRANCH), stl_branch},
    {STL_ID_DECODE, STL_FLOW_STEP(STL_ID_DECODE), stl_decode},
#if defined(STL_CFG_ZCB) || defined(STL_CFG_ZCMP)
    {STL_ID_ZC, STL_FLOW_STEP(STL_ID_ZC), stl_zc},
#endif
#ifdef STL_CFG_PMP
    {STL_ID_PMP, STL_FLOW_STEP(STL_ID_PMP), stl_pmp},
#endif
#ifdef STL_CFG_BITMANIP
    {STL_ID_BITMANIP, STL_FLOW_STEP(STL_ID_BITMANIP), stl_bitmanip},
#endif
};

#define NUM_TESTS (sizeof(tests) / sizeof(tests[0]))

int main(void) {
  stl_reg_write(STL_REG_STATUS, STL_STATUS_INJECT_START);

#ifdef STL_GENERATE_EXPECTED
  // Built to find the expected values (`make expected`): the tests return
  // their signatures as they are. Report them all.
  uint32_t flow = 0;
  for (unsigned i = 0; i < NUM_TESTS; i++) {
    uint32_t before = stl_flow;
    stl_reg_write(STL_REG_TEST_ID, tests[i].id);
    stl_reg_write(STL_REG_TEST_SIG, tests[i].run());
    flow |= (stl_flow - before) ^ tests[i].flow_step;
  }
  stl_reg_write(STL_REG_SIGNATURE, flow);
  stl_reg_write(STL_REG_STATUS, flow ? STL_STATUS_FAIL : STL_STATUS_PASS);
#else
  for (unsigned i = 0; i < NUM_TESTS; i++) {
    stl_reg_write(STL_REG_TEST_ID, tests[i].id);
    uint32_t result = stl_run(tests[i].run, tests[i].flow_step);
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
