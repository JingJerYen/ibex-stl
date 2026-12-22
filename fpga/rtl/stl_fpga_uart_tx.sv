// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// A UART transmitter: 8 data bits, no parity, one stop bit. A byte is taken
// in a cycle in which valid_i and ready_o are both high.

module stl_fpga_uart_tx #(
  parameter int unsigned ClkDiv = 104  // clock cycles for one bit
) (
  input  logic       clk_i,
  input  logic       rst_ni,
  input  logic       valid_i,
  input  logic [7:0] data_i,
  output logic       ready_o,
  output logic       tx_o
);

  logic [15:0] div_q;
  logic [3:0]  bits_q;   // bits still to send, the start and the stop bit included
  logic [9:0]  shift_q;  // sent from bit 0

  assign ready_o = bits_q == '0;
  assign tx_o    = shift_q[0];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      div_q   <= '0;
      bits_q  <= '0;
      shift_q <= '1;
    end else if (ready_o) begin
      if (valid_i) begin
        shift_q <= {1'b1, data_i, 1'b0};
        bits_q  <= 4'd10;
        div_q   <= 16'(ClkDiv - 1);
      end
    end else if (div_q != '0) begin
      div_q <= div_q - 1;
    end else begin
      shift_q <= {1'b1, shift_q[9:1]};
      bits_q  <= bits_q - 1;
      div_q   <= 16'(ClkDiv - 1);
    end
  end

endmodule
