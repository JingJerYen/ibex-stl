// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Smoke test for the fault-injection flow. Not a software test library: it only
// keeps the ALU, the multiplier/divider, the register file and the load/store
// unit busy for about a million cycles and folds everything into one word.

#include "stl_tb.h"

// The signature of a fault-free run.
#ifndef EXPECTED
#define EXPECTED 0x95e3d028
#endif

#define ROUNDS 3000

static uint8_t buf[64];

static inline uint32_t rotl(uint32_t x, unsigned n) { return (x << n) | (x >> (32 - n)); }

static inline uint32_t next(uint32_t *s) {
  uint32_t x = *s;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  return *s = x;
}

int main(void) {
  uint32_t seed = 0x2545f491;
  uint32_t acc = 0;

  stl_reg_write(STL_REG_STATUS, STL_STATUS_INJECT_START);

  for (unsigned i = 0; i < ROUNDS; i++) {
    uint32_t a = next(&seed);
    uint32_t b = next(&seed);
    unsigned sh = b & 31;

    acc = rotl(acc, 5) ^ (a + b);
    acc = rotl(acc, 5) ^ (a - b);
    acc = rotl(acc, 5) ^ (a & b) ^ (a | b) ^ (a ^ b);
    acc = rotl(acc, 5) ^ (a << sh) ^ (a >> sh) ^ (uint32_t)((int32_t)a >> sh);
    acc = rotl(acc, 5) ^ (uint32_t)((int32_t)a < (int32_t)b) ^ ((uint32_t)(a < b) << 1);

    acc = rotl(acc, 5) ^ (a * b);
    acc = rotl(acc, 5) ^ (uint32_t)(((int64_t)(int32_t)a * (int32_t)b) >> 32);
    acc = rotl(acc, 5) ^ (uint32_t)(((uint64_t)a * b) >> 32);
    acc = rotl(acc, 5) ^ (uint32_t)((int32_t)a / (int32_t)(b | 1));
    acc = rotl(acc, 5) ^ (uint32_t)((int32_t)a % (int32_t)(b | 1));
    acc = rotl(acc, 5) ^ (a / (b | 1)) ^ (a % (b | 1));

    unsigned at = (a >> 8) & 0x38;
    *(volatile uint32_t *)(buf + at) = a;
    *(volatile uint16_t *)(buf + at + 4) = (uint16_t)b;
    *(volatile uint8_t *)(buf + at + 7) = (uint8_t)(b >> 16);
    acc = rotl(acc, 5) ^ *(volatile uint32_t *)(buf + at + 4);
    acc = rotl(acc, 5) ^ (uint32_t)(*(volatile int16_t *)(buf + at + 2));
    acc = rotl(acc, 5) ^ (uint32_t)(*(volatile int8_t *)(buf + at + 3));
    acc = rotl(acc, 5) ^ *(volatile uint8_t *)(buf + at + 1);
  }

  stl_reg_write(STL_REG_SIGNATURE, acc);
  stl_reg_write(STL_REG_STATUS, acc == EXPECTED ? STL_STATUS_PASS : STL_STATUS_FAIL);
  return 0;
}
