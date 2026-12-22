// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The system the software test library runs in on an FPGA: what tb/stl_tb.sv
// is, made of things that can be built.
//
// It holds the same core (tb/stl_core.sv, with the same configuration), a
// block RAM, and a control block with the registers of the testbench's, so
// stl/config/<config>/stl_config.h and stl_expected.h are right for it as
// they are. What the testbench prints, this sends through a UART.
//
// Memory map:
//   0x0002_0000 - 0x0002_0fff  control block
//   0x0010_0000 - ...          RAM, bottom: all of it but its last 4 KiB
//   0x001f_f000 - 0x001f_ffff  RAM, top: its last 4 KiB
// An access anywhere else is answered with a bus error.
//
// The testbench has 1 MiB of RAM, and its linker script (sw/common/link.ld)
// puts the program at the bottom and the stack and the library's .stl_far at
// the very top. An FPGA of this size has no 1 MiB of block RAM. The RAM here
// is 2**RamAddrW words, and its last 4 KiB are seen at the top of that 1 MiB
// instead of behind the rest. A program linked for the testbench finds
// everything where it expects it, as long as it fits; between the two pieces
// there is nothing.
//
// Differences to the testbench's control block:
//   - A write to CHAR_OUT is sent through the UART. It is not granted before
//     the UART has taken the byte before, so a program needs no flag to wait
//     for.
//   - BUS_WAIT, new: a write of a seed that is not 0 makes the RAM and the
//     control block hold back grants in a part of the cycles, the way
//     +bus_wait=<seed> does on the testbench. A write of 0 ends it.
//   - PART_CYCLES, new and read only: the clock cycles from the last write
//     to TEST_ID to the last write to TEST_SIG.
//   - STATUS is kept and brought out, for LEDs.
//   - SIM_CTRL and the write guard do nothing.
// sw/stl_fpga.h has the two new registers.

module stl_fpga_soc #(
  parameter int unsigned ClkHz       = 12_000_000,
  parameter int unsigned Baud        = 115_200,
  parameter int unsigned RamAddrW    = 14,  // in words: 64 KiB
  parameter              RamInitFile = "stl_fpga.vmem"
) (
  input  logic clk_i,
  input  logic rst_ni,

  output logic uart_tx_o,

  // What the program last wrote to STATUS: nothing that ends a run yet,
  // "PASS", or anything else.
  output logic running_o,
  output logic passed_o,
  output logic failed_o
);

  localparam logic [11:0] RamRegion = 12'h001;        // 0x0010_0000 - 0x001f_ffff
  localparam logic [31:0] CtrlBase  = 32'h0002_0000;
  localparam logic [31:0] CtrlMask  = 32'hffff_f000;

  // ---------------------------------------------------------------------
  // Core
  // ---------------------------------------------------------------------
  logic        instr_req, instr_gnt, instr_rvalid, instr_err;
  logic [31:0] instr_addr, instr_rdata;

  logic        data_req, data_gnt, data_rvalid, data_we, data_err;
  logic [3:0]  data_be;
  logic [31:0] data_addr, data_wdata, data_rdata;

  logic [31:0] irq_q;

  stl_core u_core (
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

    .core_sleep_o           (),
    .alert_minor_o          (),
    .alert_major_internal_o (),
    .alert_major_bus_o      (),
    .double_fault_seen_o    ()
  );

  // ---------------------------------------------------------------------
  // Address decoding
  // ---------------------------------------------------------------------
  function automatic logic in_ram(input logic [31:0] addr);
    logic bottom, top;
    // Below the size of the RAM, and not in its last 4 KiB.
    bottom = (addr[19:RamAddrW+2] == '0) && (addr[RamAddrW+1:12] != '1);
    top    = addr[19:12] == '1;
    return (addr[31:20] == RamRegion) && (bottom || top);
  endfunction

  function automatic logic in_ctrl(input logic [31:0] addr);
    return (addr & CtrlMask) == CtrlBase;
  endfunction

  localparam logic [11:0] RegCharOut    = 12'h00;
  localparam logic [11:0] RegStatus     = 12'h14;
  localparam logic [11:0] RegTestId     = 12'h18;
  localparam logic [11:0] RegTestSig    = 12'h1c;
  localparam logic [11:0] RegIrq        = 12'h20;
  localparam logic [11:0] RegIrqLater   = 12'h24;
  localparam logic [11:0] RegBusWait    = 12'h30;
  localparam logic [11:0] RegPartCycles = 12'h34;

  logic [11:0] ctrl_offset;
  assign ctrl_offset = data_addr[11:0];

  // ---------------------------------------------------------------------
  // Grants
  //
  // A request is granted in the cycle it is made and answered in the next,
  // with two exceptions: the wait cycles that BUS_WAIT switches on, which
  // are those of the testbench, and a byte for the UART while it is busy.
  // ---------------------------------------------------------------------
  logic        bus_wait_en_q;
  logic [31:0] bus_wait_q;

  logic uart_ready, char_req;
  assign char_req = data_req & data_we & in_ctrl(data_addr) & (ctrl_offset == RegCharOut);

  assign instr_gnt = instr_req & ~(bus_wait_en_q & bus_wait_q[3] & bus_wait_q[11]);
  assign data_gnt  = data_req  & ~(bus_wait_en_q & bus_wait_q[7] & bus_wait_q[19])
                               & ~(char_req & ~uart_ready);

  logic instr_acc, data_acc, ctrl_we;
  assign instr_acc = instr_req & instr_gnt;
  assign data_acc  = data_req & data_gnt;
  assign ctrl_we   = data_acc & data_we & in_ctrl(data_addr);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      bus_wait_en_q <= 1'b0;
      bus_wait_q    <= 32'h1;
    end else if (ctrl_we && ctrl_offset == RegBusWait) begin
      bus_wait_en_q <= data_wdata != '0;
      bus_wait_q    <= data_wdata | 32'h1;  // the generator must not start at 0
    end else begin
      // xorshift32, as in tb/stl_tb.sv
      bus_wait_q <= xorshift32(bus_wait_q);
    end
  end

  function automatic logic [31:0] xorshift32(input logic [31:0] x);
    logic [31:0] a, b;
    a = x ^ (x << 13);
    b = a ^ (a >> 17);
    return b ^ (b << 5);
  endfunction

  // ---------------------------------------------------------------------
  // RAM
  // ---------------------------------------------------------------------
  logic [31:0] ram_instr_rdata, ram_data_rdata;
  logic        data_ram_q;
  logic [31:0] ctrl_rdata_q;
  logic [31:0] part_cycles_q;

  stl_fpga_ram #(
    .AddrW    (RamAddrW),
    .InitFile (RamInitFile)
  ) u_ram (
    .clk_i,

    .a_en_i    (instr_acc & in_ram(instr_addr)),
    .a_addr_i  (instr_addr[RamAddrW+1:2]),
    .a_rdata_o (ram_instr_rdata),

    .b_en_i    (data_acc & in_ram(data_addr)),
    .b_we_i    (data_be & {4{data_we}}),
    .b_addr_i  (data_addr[RamAddrW+1:2]),
    .b_wdata_i (data_wdata),
    .b_rdata_o (ram_data_rdata)
  );

  logic instr_ram_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      instr_rvalid <= 1'b0;
      instr_err    <= 1'b0;
      instr_ram_q  <= 1'b0;
      data_rvalid  <= 1'b0;
      data_err     <= 1'b0;
      data_ram_q   <= 1'b0;
      ctrl_rdata_q <= '0;
    end else begin
      instr_rvalid <= instr_acc;
      instr_err    <= instr_acc & ~in_ram(instr_addr);
      instr_ram_q  <= instr_acc & in_ram(instr_addr);
      data_rvalid  <= data_acc;
      data_err     <= data_acc & ~(in_ram(data_addr) | in_ctrl(data_addr));
      data_ram_q   <= data_acc & in_ram(data_addr);
      // A read of the control block returns 0, but for the one register.
      ctrl_rdata_q <= (data_acc && in_ctrl(data_addr) && ctrl_offset == RegPartCycles) ?
                      part_cycles_q : '0;
    end
  end

  // What an access outside the RAM reads is 0, as on the testbench.
  assign instr_rdata = instr_ram_q ? ram_instr_rdata : '0;
  assign data_rdata  = data_ram_q  ? ram_data_rdata  : ctrl_rdata_q;

  // ---------------------------------------------------------------------
  // UART
  // ---------------------------------------------------------------------
  stl_fpga_uart_tx #(
    .ClkDiv ((ClkHz + Baud / 2) / Baud)
  ) u_uart_tx (
    .clk_i,
    .rst_ni,
    .valid_i (char_req & data_acc),
    .data_i  (data_wdata[7:0]),
    .ready_o (uart_ready),
    .tx_o    (uart_tx_o)
  );

  // ---------------------------------------------------------------------
  // Status and the time a part takes
  // ---------------------------------------------------------------------
  localparam logic [31:0] StatusInjectStart = 32'h494e4a54;  // "INJT"
  localparam logic [31:0] StatusPass        = 32'h50415353;  // "PASS"

  logic        part_running_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      running_o      <= 1'b1;
      passed_o       <= 1'b0;
      failed_o       <= 1'b0;
      part_running_q <= 1'b0;
      part_cycles_q  <= '0;
    end else begin
      if (ctrl_we && ctrl_offset == RegStatus && data_wdata != StatusInjectStart) begin
        running_o <= 1'b0;
        passed_o  <= data_wdata == StatusPass;
        failed_o  <= data_wdata != StatusPass;
      end

      if (ctrl_we && ctrl_offset == RegTestId) begin
        part_running_q <= 1'b1;
        part_cycles_q  <= '0;
      end else if (ctrl_we && ctrl_offset == RegTestSig) begin
        part_running_q <= 1'b0;
      end else if (part_running_q) begin
        part_cycles_q <= part_cycles_q + 1;
      end
    end
  end

  // ---------------------------------------------------------------------
  // Interrupts, as in tb/stl_tb.sv
  //
  // The program drives the core's interrupt inputs itself: IRQ sets them
  // from the next cycle on, and IRQ_LATER sets them IrqLaterCycles cycles
  // after the write. The bits are laid out as in mip.
  // ---------------------------------------------------------------------
  localparam int unsigned IrqLaterCycles = 64;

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

endmodule
