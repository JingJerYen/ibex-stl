// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// For Yosys's slang frontend, which has to be told what the Xilinx cell in
// lowRISC's clock gate looks like. Yosys puts its own description of the cell
// in the place of this one.

(* blackbox *)
module BUFGCE #(
  parameter SIM_DEVICE = "7SERIES"
) (
  input  I,
  input  CE,
  output O
);
endmodule
