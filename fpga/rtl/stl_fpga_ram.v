// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The RAM of the FPGA system: one memory with two ports, written the way the
// tools want it to find block RAM. Port A reads instructions, port B reads
// and writes data, a byte at a time. Both answer in the cycle after the
// enable. A read of a word that the other port writes in the same cycle gets
// the old word.
//
// InitFile is the program: one 32-bit word in hexadecimal on each line, as
// many lines as the memory has words. scripts/fold_vmem.py writes it.
//
// This is plain Verilog, so that every tool reads the $readmemh.

module stl_fpga_ram #(
  parameter AddrW    = 14,
  parameter InitFile = "stl_fpga.vmem"
) (
  input  wire             clk_i,

  input  wire             a_en_i,
  input  wire [AddrW-1:0] a_addr_i,
  output reg  [31:0]      a_rdata_o,

  input  wire             b_en_i,
  input  wire [3:0]       b_we_i,
  input  wire [AddrW-1:0] b_addr_i,
  input  wire [31:0]      b_wdata_i,
  output reg  [31:0]      b_rdata_o
);

  reg [31:0] mem [0:(1<<AddrW)-1];

  initial $readmemh(InitFile, mem);

  always @(posedge clk_i) begin
    if (a_en_i) a_rdata_o <= mem[a_addr_i];
  end

  always @(posedge clk_i) begin
    if (b_en_i) begin
      b_rdata_o <= mem[b_addr_i];
      if (b_we_i[0]) mem[b_addr_i][7:0]   <= b_wdata_i[7:0];
      if (b_we_i[1]) mem[b_addr_i][15:8]  <= b_wdata_i[15:8];
      if (b_we_i[2]) mem[b_addr_i][23:16] <= b_wdata_i[23:16];
      if (b_we_i[3]) mem[b_addr_i][31:24] <= b_wdata_i[31:24];
    end
  end

endmodule
