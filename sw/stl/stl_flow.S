// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The flow counter; see stl.h. Only how far it moves matters, so it needs no
// initial value.

  .section .stl_data, "aw", @nobits
  .balign 4
  .globl stl_flow
  .type stl_flow, @object
stl_flow:
  .space 4
  .size stl_flow, . - stl_flow
