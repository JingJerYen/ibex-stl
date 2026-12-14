// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Self-checking unit test of rtl/stl_monitor.sv: one case per rule, each
// from a fresh reset. Prints one line per case and ends with PASS or FAIL.

module stl_monitor_tb;

  /* verilator lint_off WIDTHEXPAND */

  localparam int unsigned NumTests = 3;
  // Expected order: 5, then 3, then 7.
  localparam logic [NumTests-1:0][31:0] TestIds = {32'd7, 32'd3, 32'd5};
  localparam int unsigned MinCycles = 8;
  localparam int unsigned TimeoutCycles = 100;
  localparam int unsigned Gap = 12;  // idle cycles between reports in a good run

  localparam logic [31:0] KeyStart   = 32'h3a5c_96e1;
  localparam logic [31:0] KeyDone    = 32'hc5a3_691e;
  localparam logic [31:0] KeyDiag    = 32'h6e19_a53c;
  localparam logic [31:0] KeyDiagEnd = 32'h91e6_5ac3;

  localparam logic [7:0] AddrCmd       = 8'h00;
  localparam logic [7:0] AddrId        = 8'h04;
  localparam logic [7:0] AddrValue     = 8'h08;
  localparam logic [7:0] AddrInv       = 8'h0c;
  localparam logic [7:0] AddrStatus    = 8'h10;
  localparam logic [7:0] AddrCause     = 8'h14;
  localparam logic [7:0] AddrFailId    = 8'h18;
  localparam logic [7:0] AddrFailValue = 8'h1c;
  localparam logic [7:0] AddrCount     = 8'h20;

  localparam int CauseNone = 0, CauseBadCmd = 1, CauseProtocol = 2, CauseBadWrite = 3,
                 CauseBadAddr = 4, CauseNonZero = 5, CauseNotInverted = 6, CauseWrongId = 7,
                 CauseTooEarly = 8, CauseTimeout = 9, CauseCount = 10, CauseDiagMissed = 11;

  logic        clk;
  logic        rst_n = 1'b0;
  logic        req = 1'b0;
  logic        we = 1'b0;
  logic [3:0]  be = 4'h0;
  logic [7:0]  addr = '0;
  logic [31:0] wdata = '0;
  logic        rvalid;
  logic [31:0] rdata;
  logic [1:0]  alarm;
  logic        done;
  logic        diag;

  stl_monitor #(
    .NumTests     (NumTests),
    .TestIds      (TestIds),
    .MinCycles    (MinCycles),
    .TimeoutCycles(TimeoutCycles)
  ) dut (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .req_i   (req),
    .we_i    (we),
    .be_i    (be),
    .addr_i  (addr),
    .wdata_i (wdata),
    .rvalid_o(rvalid),
    .rdata_o (rdata),
    .alarm_o (alarm),
    .done_o  (done),
    .diag_o  (diag)
  );

  initial begin
    clk = 1'b0;
    forever #5 clk = ~clk;
  end

  int failures = 0;
  int cases = 0;

  task automatic idle(int unsigned n);
    repeat (n) @(posedge clk);
  endtask

  task automatic reset();
    @(negedge clk);
    rst_n = 1'b0;
    idle(2);
    @(negedge clk);
    rst_n = 1'b1;
  endtask

  // One bus access, held for one cycle from a falling edge; it takes two
  // cycles, since the next one starts at the following falling edge.
  task automatic wr(logic [7:0] a, logic [31:0] d, logic [3:0] b = 4'hf);
    @(negedge clk);
    req = 1'b1; we = 1'b1; be = b; addr = a; wdata = d;
    @(negedge clk);
    req = 1'b0; we = 1'b0; be = 4'h0;
  endtask

  task automatic rd(logic [7:0] a, output logic [31:0] d);
    @(negedge clk);
    req = 1'b1; we = 1'b0; be = 4'hf; addr = a;
    @(negedge clk);
    req = 1'b0;
    // The answer came with the edge in between.
    if (!rvalid) begin failures++; $display("FAIL no rvalid for a read of 0x%02h", a); end
    d = rdata;
  endtask

  task automatic report(logic [31:0] id, logic [31:0] value);
    wr(AddrId, id);
    wr(AddrValue, value);
    wr(AddrInv, ~value);
  endtask

  task automatic good_run_reports(int unsigned n);
    for (int unsigned i = 0; i < n; i++) begin
      idle(Gap);
      report(TestIds[i], 32'h0);
    end
  endtask

  // Compare the outputs and registers with what a case expects. A negative
  // fail ID or value is not checked.
  task automatic expect_state(string name, int cause, logic want_done,
                              longint want_fail_id = -1, longint want_fail_val = -1);
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] status, got_cause, fail_id, fail_val, count;
    /* verilator lint_on UNUSEDSIGNAL */
    logic ok;
    rd(AddrStatus, status);
    rd(AddrCause, got_cause);
    rd(AddrFailId, fail_id);
    rd(AddrFailValue, fail_val);
    rd(AddrCount, count);
    ok = got_cause == 32'(cause)
         && alarm == (cause == CauseNone ? 2'b01 : 2'b10)
         && status[0] == (cause != CauseNone)
         && done == want_done
         && (want_fail_id < 0 || fail_id == 32'(want_fail_id))
         && (want_fail_val < 0 || fail_val == 32'(want_fail_val));
    cases++;
    if (!ok) failures++;
    $display("%-4s %-34s cause=%0d alarm=%b done=%b status=0x%02h count=%0d fail_id=%0d fail_value=0x%08h",
             ok ? "ok" : "FAIL", name, got_cause, alarm, done, status[7:0], count, fail_id, fail_val);
  endtask

  initial begin
    logic [31:0] v;

    reset();
    expect_state("after reset", CauseNone, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    good_run_reports(NumTests);
    wr(AddrCmd, KeyDone);
    expect_state("good run", CauseNone, 1'b1);
    rd(AddrCount, v);
    if (v != NumTests) begin failures++; $display("FAIL count after good run: %0d", v); end
    idle(3 * TimeoutCycles);
    expect_state("good run, long after done", CauseNone, 1'b1);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(5, 32'h0);
    idle(Gap); report(3, 32'h0000_0400);
    expect_state("test reports a failure", CauseNonZero, 1'b0, 3, 32'h0000_0400);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); wr(AddrId, 5); wr(AddrValue, 0); wr(AddrInv, 32'hffff_feff);
    expect_state("INV not the inverse", CauseNotInverted, 1'b0, 5, 32'hffff_feff);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(3, 32'h0);
    expect_state("test out of order", CauseWrongId, 1'b0, 3);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(5, 32'h0);
    idle(Gap); report(7, 32'h0);
    expect_state("test skipped", CauseWrongId, 1'b0, 7);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(5, 32'h0);
    idle(Gap); report(5, 32'h0);
    expect_state("test repeated", CauseWrongId, 1'b0, 5);

    reset();
    wr(AddrCmd, KeyStart);
    good_run_reports(NumTests);
    idle(Gap); report(5, 32'h0);
    expect_state("report beyond the last test", CauseWrongId, 1'b0, 5);

    reset();
    wr(AddrCmd, KeyStart);
    good_run_reports(NumTests - 1);
    wr(AddrCmd, KeyDone);
    expect_state("done before every test", CauseCount, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(5, 32'h0);
    report(3, 32'h0);
    expect_state("report too soon", CauseTooEarly, 1'b0, 3);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(5, 32'h0);
    idle(TimeoutCycles + 5);
    expect_state("no report in time", CauseTimeout, 1'b0);

    reset();
    idle(TimeoutCycles + 5);
    expect_state("never started", CauseTimeout, 1'b0);

    reset();
    wr(AddrCmd, KeyStart ^ 32'h0000_0010);
    expect_state("command key one bit off", CauseBadCmd, 1'b0, -1, KeyStart ^ 32'h0000_0010);

    reset();
    wr(AddrCmd, KeyStart, 4'b0111);
    expect_state("partial write", CauseBadWrite, 1'b0);

    reset();
    wr(AddrStatus, 32'h0);
    expect_state("write to a read-only register", CauseBadAddr, 1'b0);

    reset();
    wr(8'h40, 32'h0);
    expect_state("write to no register", CauseBadAddr, 1'b0);

    reset();
    report(5, 32'h0);
    expect_state("report before start", CauseProtocol, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); wr(AddrValue, 32'h0);
    expect_state("VALUE before ID", CauseProtocol, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); wr(AddrId, 5); wr(AddrInv, 32'hffff_ffff);
    expect_state("INV before VALUE", CauseProtocol, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    wr(AddrCmd, KeyStart);
    expect_state("started twice", CauseProtocol, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    good_run_reports(NumTests);
    wr(AddrCmd, KeyDone);
    idle(Gap); report(5, 32'h0);
    expect_state("report after done", CauseProtocol, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(3, 32'h0);              // first cause: wrong ID
    idle(Gap); report(5, 32'h1);              // would be a failure too
    wr(AddrCmd, 32'h1234_5678);               // and a bad command
    expect_state("first cause is kept", CauseWrongId, 1'b0, 3);

    reset();
    wr(AddrCmd, KeyStart);
    idle(Gap); report(3, 32'h0);
    good_run_reports(NumTests);
    wr(AddrCmd, KeyDone);
    expect_state("alarm stays through a good run", CauseWrongId, 1'b0);

    // Diagnostic mode: a forced failure must raise the alarm, KeyDiagEnd
    // clears it, and a run afterwards is judged as usual.
    reset();
    wr(AddrCmd, KeyDiag);
    if (!diag) begin failures++; $display("FAIL diag output not set in diagnostic mode"); end
    report(32'hdead, 32'h1);
    expect_state("diagnostic: forced failure", CauseNonZero, 1'b0, 32'hdead, 32'h1);
    wr(AddrCmd, KeyDiagEnd);
    expect_state("diagnostic: ended", CauseNone, 1'b0);
    rd(AddrStatus, v);
    if (!v[4]) begin failures++; $display("FAIL diagnostic-passed bit not set"); end
    wr(AddrCmd, KeyStart);
    good_run_reports(NumTests);
    wr(AddrCmd, KeyDone);
    expect_state("diagnostic, then good run", CauseNone, 1'b1);

    reset();
    wr(AddrCmd, KeyDiag);
    report(32'hdead, 32'h0);                  // passes: the alarm is not exercised
    wr(AddrCmd, KeyDiagEnd);
    expect_state("diagnostic: no alarm to clear", CauseDiagMissed, 1'b0);

    reset();
    wr(AddrCmd, KeyDiagEnd);
    expect_state("diagnostic end outside diagnostic", CauseProtocol, 1'b0);

    reset();
    wr(AddrCmd, KeyStart);
    wr(AddrCmd, KeyDiag);
    expect_state("diagnostic during a run", CauseProtocol, 1'b0);

    $display("%0d cases, %0d failed: %s", cases, failures, failures == 0 ? "PASS" : "FAIL");
    if (failures != 0) $fatal(1, "stl_monitor unit test failed");
    $finish;
  end

endmodule
