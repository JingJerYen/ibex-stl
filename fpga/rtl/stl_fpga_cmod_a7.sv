// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The software test library on a Digilent Cmod A7 (cmod_a7.xdc has the pins).
//
// The system (stl_fpga_soc.sv) runs on the board's 12 MHz oscillator as it
// is. The program is in the block RAM from configuration on and starts by
// itself; BTN0 starts it again.
//
//   UART      115200 baud, 8 data bits, no parity, 1 stop bit, through the
//             board's USB connector
//   BTN0      reset: the program runs again from its start
//   LED1      on when the program has finished and every part passed
//   LED2      blinks, about once a second, whenever the FPGA is configured
//   RGB LED   blue while the program runs, green when every part passed,
//             red when one did not or the program stopped in a trap
//
// The clock buffers are left to the tools: both flows put a global buffer
// on sysclk without being asked.

module stl_fpga_cmod_a7 #(
  parameter int unsigned ClkHz       = 12_000_000,
  parameter int unsigned Baud        = 115_200,
  parameter int unsigned RamAddrW    = 14,
  parameter              RamInitFile = "stl_fpga.vmem",
  // The reset lasts 2**ResetW cycles after configuration and after BTN0 is
  // let go: 22 ms at 12 MHz, which is longer than the button bounces.
  parameter int unsigned ResetW      = 18
) (
  input  logic       sysclk,
  input  logic [1:0] btn,
  output logic [1:0] led,
  output logic       led0_r,
  output logic       led0_g,
  output logic       led0_b,
  output logic       uart_rxd_out  // named from the side of the USB bridge: the FPGA sends on it
);

  // The registers here have no reset: they start from their initial values,
  // which an FPGA gives them when it is configured. The reset counter can be
  // set from outside in simulation; sim/sim_main.cpp says what for.
  logic            btn_meta_q = 1'b0;
  logic            btn_q      = 1'b0;
  logic [ResetW:0] reset_cnt_q /* verilator public_flat_rw */ = '0;
  logic            rst_n;

  always_ff @(posedge sysclk) begin
    btn_meta_q <= btn[0];
    btn_q      <= btn_meta_q;
    if (btn_q) begin
      reset_cnt_q <= '0;
    end else if (!reset_cnt_q[ResetW]) begin
      reset_cnt_q <= reset_cnt_q + 1'b1;
    end
  end

  assign rst_n = reset_cnt_q[ResetW];

  logic running, passed, failed;

  stl_fpga_soc #(
    .ClkHz       (ClkHz),
    .Baud        (Baud),
    .RamAddrW    (RamAddrW),
    .RamInitFile (RamInitFile)
  ) u_soc (
    .clk_i     (sysclk),
    .rst_ni    (rst_n),
    .uart_tx_o (uart_rxd_out),
    .running_o (running),
    .passed_o  (passed),
    .failed_o  (failed)
  );

  logic [23:0] blink_q = '0;
  always_ff @(posedge sysclk) blink_q <= blink_q + 1'b1;

  assign led[0] = passed;
  assign led[1] = blink_q[23];

  // The RGB LED lights when its pin is low. It is very bright: it is on for
  // one cycle in eight.
  logic dim;
  assign dim    = blink_q[2:0] == '0;
  assign led0_r = ~(failed & dim);
  assign led0_g = ~(passed & dim);
  assign led0_b = ~(running & rst_n & dim);

  logic unused_btn;
  assign unused_btn = btn[1];

endmodule
