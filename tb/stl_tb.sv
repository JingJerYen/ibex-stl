// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Minimal core-level testbench for running a self-test library on Ibex.
//
// It holds one Ibex core (see stl_core.sv), a RAM for instructions
// and data, and a memory-mapped control block that hands every write to the
// C++ side. Clock and reset are driven from C++.
//
// Memory map (the same as Ibex's simple_system, so its software runs here):
//   0x0002_0000 - 0x0002_0fff  control block (see stl_mmio_write in main.cpp)
//   0x0010_0000 - 0x001f_ffff  RAM, 1 MiB
// An access anywhere else is answered with a bus error.
//
// The core's outputs are brought out as obs_* ports. The C++ side folds them
// into a hash every cycle, which tells whether a fault reached the boundary
// of the core, whatever the program itself concludes.

module stl_tb (
  input  logic        clk_i,
  input  logic        rst_ni,

  output logic        obs_instr_req_o,
  output logic [31:0] obs_instr_addr_o,
  output logic        obs_data_req_o,
  output logic        obs_data_we_o,
  output logic [3:0]  obs_data_be_o,
  output logic [31:0] obs_data_addr_o,
  output logic [31:0] obs_data_wdata_o,
  output logic        obs_core_sleep_o,
  output logic        obs_alert_minor_o,
  output logic        obs_alert_major_internal_o,
  output logic        obs_alert_major_bus_o,
  output logic        obs_double_fault_seen_o
);

  import "DPI-C" context function void stl_mmio_write(input int unsigned offset,
                                                      input int unsigned wdata);

  localparam logic [31:0] RamBase  = 32'h0010_0000;
  localparam int unsigned RamAddrW = 18;  // in words: 1 MiB
  // The address bits that select the RAM: all above the word index and the
  // two bits that select a byte in the word.
  localparam logic [31:0] RamMask  = ~32'((1 << (RamAddrW + 2)) - 1);
  // STL_CTRL_BASE and STL_CTRL_SIZE in sw/common/stl_regs.h say the same.
  localparam logic [31:0] CtrlBase = 32'h0002_0000;
  localparam logic [31:0] CtrlMask = 32'hffff_f000;

  // ---------------------------------------------------------------------
  // Core
  // ---------------------------------------------------------------------
  logic        instr_req, instr_gnt, instr_rvalid, instr_err;
  logic [31:0] instr_addr, instr_rdata;

  logic        data_req, data_gnt, data_rvalid, data_we, data_err;
  logic [3:0]  data_be;
  logic [31:0] data_addr, data_wdata, data_rdata;

  logic        core_sleep, alert_minor, alert_major_internal, alert_major_bus;
  logic        double_fault_seen;

  // The core, its configuration and its static inputs are in stl_core.sv.
  // Interrupts and the debug request are not driven yet.
  stl_core #(
    .BootAddr (RamBase)
  ) u_core (
    .clk_i,
    .rst_ni,

    .instr_req_o            (instr_req),
    .instr_gnt_i            (instr_gnt),
    .instr_rvalid_i         (instr_rvalid),
    .instr_addr_o           (instr_addr),
    .instr_rdata_i          (instr_rdata),
    .instr_err_i            (instr_err),

    .data_req_o             (data_req),
    .data_gnt_i             (data_gnt),
    .data_rvalid_i          (data_rvalid),
    .data_we_o              (data_we),
    .data_be_o              (data_be),
    .data_addr_o            (data_addr),
    .data_wdata_o           (data_wdata),
    .data_rdata_i           (data_rdata),
    .data_err_i             (data_err),

    .irq_software_i         (1'b0),
    .irq_timer_i            (1'b0),
    .irq_external_i         (1'b0),
    .irq_fast_i             (15'b0),
    .irq_nm_i               (1'b0),

    .debug_req_i            (1'b0),

    .core_sleep_o           (core_sleep),
    .alert_minor_o          (alert_minor),
    .alert_major_internal_o (alert_major_internal),
    .alert_major_bus_o      (alert_major_bus),
    .double_fault_seen_o    (double_fault_seen)
  );

  // ---------------------------------------------------------------------
  // Memory and control block
  //
  // Both sides grant in the cycle of the request and answer in the next.
  // ---------------------------------------------------------------------
  logic [31:0] mem [2**RamAddrW];

  initial begin
    string vmem;
    if ($value$plusargs("vmem=%s", vmem)) $readmemh(vmem, mem);
  end

  function automatic logic in_ram(input logic [31:0] addr);
    return (addr & RamMask) == RamBase;
  endfunction

  function automatic logic in_ctrl(input logic [31:0] addr);
    return (addr & CtrlMask) == CtrlBase;
  endfunction

  logic [RamAddrW-1:0] instr_idx, data_idx;
  assign instr_idx = instr_addr[RamAddrW+1:2];
  assign data_idx  = data_addr[RamAddrW+1:2];

  assign instr_gnt = instr_req;
  assign data_gnt  = data_req;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      instr_rvalid <= 1'b0;
      instr_err    <= 1'b0;
      data_rvalid  <= 1'b0;
      data_err     <= 1'b0;
    end else begin
      instr_rvalid <= instr_req;
      instr_err    <= instr_req & ~in_ram(instr_addr);
      data_rvalid  <= data_req;
      data_err     <= data_req & ~(in_ram(data_addr) | in_ctrl(data_addr));
    end
  end

  always_ff @(posedge clk_i) begin
    if (instr_req) instr_rdata <= in_ram(instr_addr) ? mem[instr_idx] : '0;

    // Nothing is written while the core is in reset: its outputs mean nothing
    // until the reset has taken effect.
    if (data_req && rst_ni) begin
      data_rdata <= in_ram(data_addr) ? mem[data_idx] : '0;
      if (data_we && in_ram(data_addr)) begin
        for (int unsigned b = 0; b < 4; b++) begin
          if (data_be[b]) mem[data_idx][8*b+:8] <= data_wdata[8*b+:8];
        end
      end
      if (data_we && in_ctrl(data_addr)) begin
        stl_mmio_write(data_addr & ~CtrlMask, data_wdata);
      end
    end
  end

  // ---------------------------------------------------------------------
  // Observation points
  //
  // Every output that stl_core brings out: the two bus requests with their
  // address, strobes and write data, and the status outputs. observe() in
  // main.cpp compares them with the fault-free run every cycle, and says how
  // that relates to Ibex's lockstep.
  // ---------------------------------------------------------------------
  assign obs_instr_req_o            = instr_req;
  assign obs_instr_addr_o           = instr_addr;
  assign obs_data_req_o             = data_req;
  assign obs_data_we_o              = data_we;
  assign obs_data_be_o              = data_be;
  assign obs_data_addr_o            = data_addr;
  assign obs_data_wdata_o           = data_wdata;
  assign obs_core_sleep_o           = core_sleep;
  assign obs_alert_minor_o          = alert_minor;
  assign obs_alert_major_internal_o = alert_major_internal;
  assign obs_alert_major_bus_o      = alert_major_bus;
  assign obs_double_fault_seen_o    = double_fault_seen;

endmodule
