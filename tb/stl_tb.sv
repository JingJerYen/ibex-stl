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
//   0x0002_0000 - 0x0002_0fff  control block (see stl_mmio_write in main.cpp),
//                              the interrupt inputs of the core and the write
//                              guard, below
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
  import "DPI-C" context function void stl_guard_hit(input int unsigned addr);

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

  logic [31:0] irq_q;
  logic [31:0] guard_lo_q, guard_hi_q;

  // The core, its configuration and its static inputs are in stl_core.sv.
  // The debug request is not driven yet.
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

    .irq_software_i         (irq_q[3]),
    .irq_timer_i            (irq_q[7]),
    .irq_external_i         (irq_q[11]),
    .irq_fast_i             (irq_q[30:16]),
    .irq_nm_i               (irq_q[31]),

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
  //
  // With +bus_wait=<seed> a request is kept waiting for its grant in a part
  // of the cycles, differently for each seed. Nothing a program computes may
  // depend on that, and a self-test's signature least of all: it is how the
  // library is checked against timing it was not written on.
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

  logic        bus_wait_en;
  logic [31:0] bus_wait_seed, bus_wait_q;

  initial begin
    bus_wait_seed = 32'h0;
    bus_wait_en   = $value$plusargs("bus_wait=%d", bus_wait_seed) != 0;
  end

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      bus_wait_q <= bus_wait_seed | 32'h1;  // the generator must not start at 0
    end else begin
      // xorshift32
      automatic logic [31:0] x = bus_wait_q;
      x ^= x << 13;
      x ^= x >> 17;
      x ^= x << 5;
      bus_wait_q <= x;
    end
  end

  assign instr_gnt = instr_req & ~(bus_wait_en & bus_wait_q[3] & bus_wait_q[11]);
  assign data_gnt  = data_req  & ~(bus_wait_en & bus_wait_q[7] & bus_wait_q[19]);

  logic instr_acc, data_acc;
  assign instr_acc = instr_req & instr_gnt;
  assign data_acc  = data_req & data_gnt;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      instr_rvalid <= 1'b0;
      instr_err    <= 1'b0;
      data_rvalid  <= 1'b0;
      data_err     <= 1'b0;
    end else begin
      instr_rvalid <= instr_acc;
      instr_err    <= instr_acc & ~in_ram(instr_addr);
      data_rvalid  <= data_acc;
      data_err     <= data_acc & ~(in_ram(data_addr) | in_ctrl(data_addr));
    end
  end

  always_ff @(posedge clk_i) begin
    if (instr_acc) instr_rdata <= in_ram(instr_addr) ? mem[instr_idx] : '0;

    // Nothing is written while the core is in reset: its outputs mean nothing
    // until the reset has taken effect.
    if (data_acc && rst_ni) begin
      data_rdata <= in_ram(data_addr) ? mem[data_idx] : '0;
      if (data_we && in_ram(data_addr)) begin
        for (int unsigned b = 0; b < 4; b++) begin
          if (data_be[b]) mem[data_idx][8*b+:8] <= data_wdata[8*b+:8];
        end
        if (guard_hi_q != '0 && (data_addr < guard_lo_q || data_addr >= guard_hi_q)) begin
          stl_guard_hit(data_addr);
        end
      end
      if (data_we && in_ctrl(data_addr)) begin
        stl_mmio_write(data_addr & ~CtrlMask, data_wdata);
      end
    end
  end

  // ---------------------------------------------------------------------
  // Interrupts
  //
  // The program drives the core's interrupt inputs itself, by writing to the
  // control block: STL_REG_IRQ sets them from the next cycle on, and
  // STL_REG_IRQ_LATER sets them IrqLaterCycles cycles after the write, which
  // gives the program time to go to sleep first. The bits are laid out as in
  // mip; sw/common/stl_regs.h has the offsets, the bits and the delay, and
  // has to agree with what is here.
  // ---------------------------------------------------------------------
  localparam logic [31:0] RegIrq         = 32'h20;
  localparam logic [31:0] RegIrqLater    = 32'h24;
  localparam int unsigned IrqLaterCycles = 64;

  logic        ctrl_we;
  logic [31:0] ctrl_offset;
  assign ctrl_we     = data_acc & data_we & in_ctrl(data_addr);
  assign ctrl_offset = data_addr & ~CtrlMask;

  logic [31:0] irq_later_q;
  logic [7:0]  irq_later_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      irq_q           <= '0;
      irq_later_q     <= '0;
      irq_later_cnt_q <= '0;
    end else begin
      if (irq_later_cnt_q != 0) begin
        irq_later_cnt_q <= irq_later_cnt_q - 1;
        if (irq_later_cnt_q == 1) irq_q <= irq_later_q;
      end
      if (ctrl_we && ctrl_offset == RegIrqLater) begin
        irq_later_q     <= data_wdata;
        irq_later_cnt_q <= 8'(IrqLaterCycles);
      end
      if (ctrl_we && ctrl_offset == RegIrq) irq_q <= data_wdata;
    end
  end

  // ---------------------------------------------------------------------
  // Write guard
  //
  // A program can name a range of the RAM and have every write outside it
  // reported (stl_guard_hit in main.cpp), until it sets the upper end back to
  // 0. The write itself is done all the same. The address is that of the bus,
  // so the guard works in whole words. See sw/common/stl_regs.h.
  // ---------------------------------------------------------------------
  localparam logic [31:0] RegGuardLo = 32'h28;
  localparam logic [31:0] RegGuardHi = 32'h2c;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      guard_lo_q <= '0;
      guard_hi_q <= '0;
    end else begin
      if (ctrl_we && ctrl_offset == RegGuardLo) guard_lo_q <= data_wdata;
      if (ctrl_we && ctrl_offset == RegGuardHi) guard_hi_q <= data_wdata;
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
