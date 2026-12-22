// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Result monitor for the software test library.
//
// The core runs the tests and reports each result here; this block, not the
// core, decides whether the run passed. A fault that breaks a test can also
// break the code that judges the test, so a core cannot be trusted to judge
// itself. See doc/monitor.md for the protocol and its reasoning.
//
// A run, as the core sees it:
//
//   CMD   <- KeyStart
//   for every test, in the order of TestIds:
//     ID    <- the test's number
//     VALUE <- what the test returned: 0 if it passed
//     INV   <- the bitwise inverse of that value
//   CMD   <- KeyDone
//
// The block raises its alarm on the first thing that does not fit: a value
// other than 0, an INV that is not the inverse, a test out of order, missing
// or repeated, a report too soon after the previous event or none for
// TimeoutCycles, a command that is not one of the keys, a partial write, a
// write to an address it does not have, or any register written out of turn.
// The alarm stays until reset. The first cause is kept for software to read.
//
// Diagnostic mode lets software check that the alarm works before relying on
// it: after KeyDiag it sends a report that must fail, and KeyDiagEnd clears
// the alarm only if it was raised; if it was not, KeyDiagEnd raises it.
//
// Register interface: the same handshake as the Ibex data bus. Every request
// is granted at once and answered in the next cycle. Offsets are in bytes;
// writes must be whole, aligned words.
//
//   0x00 CMD         W   a command key
//   0x04 ID         W   number of the test being reported
//   0x08 VALUE       W   its result
//   0x0c INV         W   the inverse of its result; completes the report
//   0x10 STATUS      R   [0] alarm, [1] done, [3:2] state, [4] diagnostic passed
//   0x14 CAUSE       R   first cause of the alarm, 0 if none
//   0x18 FAIL_ID     R   the ID reported when the alarm was raised
//   0x1c FAIL_VALUE  R   the value that broke the rule
//   0x20 COUNT       R   reports accepted in this run

module stl_monitor #(
  // The tests a run must report, in order: TestIds[0] first.
  parameter int unsigned NumTests = 1,
  parameter logic [NumTests-1:0][31:0] TestIds = '0,
  // A report completed fewer cycles than this after the previous event
  // raises the alarm; 0 sets no lower bound.
  parameter int unsigned MinCycles = 0,
  // Cycles without an event before the alarm is raised. Events: reset, a
  // command that changes the state, an accepted report.
  parameter int unsigned TimeoutCycles = 1_000_000
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        req_i,
  input  logic        we_i,
  input  logic [3:0]  be_i,
  input  logic [7:0]  addr_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // 2'b01 while all is well, 2'b10 once the alarm is raised. A receiver
  // takes anything but 2'b01 as an alarm, so one wire stuck at either value
  // cannot hide it.
  output logic [1:0]  alarm_o,
  // Every test reported in order, KeyDone accepted, no alarm.
  output logic        done_o,
  output logic        diag_o
);

  // Command keys. Any two differ in at least 16 bits, and each has 16 bits
  // set, so a few wrong bits on the way cannot turn one into another, and
  // neither all zeros nor all ones is a key.
  localparam logic [31:0] KeyStart   = 32'h3a5c_96e1;
  localparam logic [31:0] KeyDone    = 32'hc5a3_691e;
  localparam logic [31:0] KeyDiag    = 32'h6e19_a53c;
  localparam logic [31:0] KeyDiagEnd = 32'h91e6_5ac3;

  localparam logic [5:0] RegCmd       = 6'h00;
  localparam logic [5:0] RegId        = 6'h01;
  localparam logic [5:0] RegValue     = 6'h02;
  localparam logic [5:0] RegInv       = 6'h03;
  localparam logic [5:0] RegStatus    = 6'h04;
  localparam logic [5:0] RegCause     = 6'h05;
  localparam logic [5:0] RegFailId    = 6'h06;
  localparam logic [5:0] RegFailValue = 6'h07;
  localparam logic [5:0] RegCount     = 6'h08;

  // Causes of the alarm.
  localparam logic [3:0] CauseNone        = 4'd0;
  localparam logic [3:0] CauseBadCmd      = 4'd1;   // CMD written with no key
  localparam logic [3:0] CauseProtocol    = 4'd2;   // a register written out of turn
  localparam logic [3:0] CauseBadWrite    = 4'd3;   // not all four bytes written
  localparam logic [3:0] CauseBadAddr     = 4'd4;   // write to no writable register
  localparam logic [3:0] CauseNonZero     = 4'd5;   // a test reported a failure
  localparam logic [3:0] CauseNotInverted = 4'd6;   // INV is not the inverse of VALUE
  localparam logic [3:0] CauseWrongId     = 4'd7;   // test out of order, missing or repeated
  localparam logic [3:0] CauseTooEarly    = 4'd8;   // report sooner than MinCycles
  localparam logic [3:0] CauseTimeout     = 4'd9;   // nothing for TimeoutCycles
  localparam logic [3:0] CauseCount       = 4'd10;  // KeyDone before every test reported
  localparam logic [3:0] CauseDiagMissed  = 4'd11;  // diagnostic mode saw no alarm

  typedef enum logic [1:0] {
    Idle = 2'd0,
    Diag = 2'd1,
    Run  = 2'd2,
    Done = 2'd3
  } state_e;

  // Where a report stands: nothing yet, ID written, ID and VALUE written.
  typedef enum logic [1:0] {
    StepId    = 2'd0,
    StepValue = 2'd1,
    StepInv   = 2'd2
  } step_e;

  state_e      state_q, state_d;
  step_e       step_q, step_d;
  logic [31:0] rep_id_q, rep_id_d;
  logic [31:0] rep_val_q, rep_val_d;
  logic [31:0] count_q, count_d;
  logic [31:0] since_q, since_d;
  logic        alarm_q, alarm_d;
  logic [3:0]  cause_q, cause_d;
  logic [31:0] fail_id_q, fail_id_d;
  logic [31:0] fail_val_q, fail_val_d;
  logic        diag_ok_q, diag_ok_d;

  logic       write;
  logic [5:0] reg_sel;
  assign write   = req_i & we_i;
  assign reg_sel = addr_i[7:2];

  logic too_early;
  if (MinCycles == 0) begin : gen_no_min
    assign too_early = 1'b0;
  end else begin : gen_min
    assign too_early = since_q < MinCycles;
  end

  // What the current write would do, before the rules are checked.
  logic [3:0]  cause;      // the rule it breaks, CauseNone if none
  logic [31:0] cause_val;  // the value that broke it

  always_comb begin
    state_d    = state_q;
    step_d     = step_q;
    rep_id_d   = rep_id_q;
    rep_val_d  = rep_val_q;
    count_d    = count_q;
    since_d    = (since_q == '1) ? since_q : since_q + 32'd1;
    alarm_d    = alarm_q;
    cause_d    = cause_q;
    fail_id_d  = fail_id_q;
    fail_val_d = fail_val_q;
    diag_ok_d  = diag_ok_q;
    cause      = CauseNone;
    cause_val  = wdata_i;

    if (write && be_i != 4'hf) begin
      cause = CauseBadWrite;
    end else if (write && addr_i[1:0] != 2'b00) begin
      cause = CauseBadAddr;
    end else if (write) begin
      unique case (reg_sel)
        RegCmd: begin
          if (wdata_i == KeyStart) begin
            if (state_q == Idle) begin
              state_d = Run;
              step_d  = StepId;
              count_d = '0;
              since_d = '0;
            end else begin
              cause = CauseProtocol;
            end
          end else if (wdata_i == KeyDone) begin
            if (state_q != Run || step_q != StepId) begin
              cause = CauseProtocol;
            end else if (count_q != NumTests) begin
              cause = CauseCount;
            end else begin
              state_d = Done;
              since_d = '0;
            end
          end else if (wdata_i == KeyDiag) begin
            if (state_q == Idle) begin
              state_d = Diag;
              step_d  = StepId;
              since_d = '0;
            end else begin
              cause = CauseProtocol;
            end
          end else if (wdata_i == KeyDiagEnd) begin
            if (state_q != Diag) begin
              cause = CauseProtocol;
            end else if (!alarm_q) begin
              cause = CauseDiagMissed;
            end else begin
              // The forced failure was caught: the alarm works. Clear it.
              state_d    = Idle;
              since_d    = '0;
              alarm_d    = 1'b0;
              cause_d    = CauseNone;
              fail_id_d  = '0;
              fail_val_d = '0;
              diag_ok_d  = 1'b1;
            end
          end else begin
            cause = CauseBadCmd;
          end
        end
        RegId: begin
          if ((state_q == Run || state_q == Diag) && step_q == StepId) begin
            rep_id_d = wdata_i;
            step_d   = StepValue;
          end else begin
            cause = CauseProtocol;
          end
        end
        RegValue: begin
          if ((state_q == Run || state_q == Diag) && step_q == StepValue) begin
            rep_val_d = wdata_i;
            step_d    = StepInv;
          end else begin
            cause = CauseProtocol;
          end
        end
        RegInv: begin
          if ((state_q == Run || state_q == Diag) && step_q == StepInv) begin
            step_d = StepId;
            if (rep_val_q != '0) begin
              cause     = CauseNonZero;
              cause_val = rep_val_q;
            end else if (wdata_i != ~rep_val_q) begin
              cause = CauseNotInverted;
            end else if (state_q == Run) begin
              // Diagnostic reports are only checked for their value.
              if (count_q >= NumTests || rep_id_q != TestIds[count_q[$clog2(NumTests+1)-1:0]]) begin
                cause = CauseWrongId;
              end else if (too_early) begin
                cause = CauseTooEarly;
              end else begin
                count_d = count_q + 32'd1;
                since_d = '0;
              end
            end
          end else begin
            cause = CauseProtocol;
          end
        end
        default: cause = CauseBadAddr;
      endcase
    end

    if (cause == CauseNone && state_q != Done && since_q >= TimeoutCycles) begin
      cause     = CauseTimeout;
      cause_val = since_q;
    end

    // Only the first cause is kept; the alarm stays until reset (or the end
    // of diagnostic mode, above).
    if (cause != CauseNone && !alarm_q) begin
      alarm_d    = 1'b1;
      cause_d    = cause;
      fail_id_d  = rep_id_q;
      fail_val_d = cause_val;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q    <= Idle;
      step_q     <= StepId;
      rep_id_q   <= '0;
      rep_val_q  <= '0;
      count_q    <= '0;
      since_q    <= '0;
      alarm_q    <= 1'b0;
      cause_q    <= CauseNone;
      fail_id_q  <= '0;
      fail_val_q <= '0;
      diag_ok_q  <= 1'b0;
    end else begin
      state_q    <= state_d;
      step_q     <= step_d;
      rep_id_q   <= rep_id_d;
      rep_val_q  <= rep_val_d;
      count_q    <= count_d;
      since_q    <= since_d;
      alarm_q    <= alarm_d;
      cause_q    <= cause_d;
      fail_id_q  <= fail_id_d;
      fail_val_q <= fail_val_d;
      diag_ok_q  <= diag_ok_d;
    end
  end

  // Reads see the registers as they were before the request.
  logic [31:0] rdata;
  always_comb begin
    unique case (reg_sel)
      RegStatus:    rdata = {27'b0, diag_ok_q, state_q, state_q == Done, alarm_q};
      RegCause:     rdata = {28'b0, cause_q};
      RegFailId:    rdata = fail_id_q;
      RegFailValue: rdata = fail_val_q;
      RegCount:     rdata = count_q;
      default:      rdata = '0;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rvalid_o <= 1'b0;
      rdata_o  <= '0;
    end else begin
      rvalid_o <= req_i;
      rdata_o  <= (req_i && !we_i) ? rdata : '0;
    end
  end

  assign alarm_o = alarm_q ? 2'b10 : 2'b01;
  assign done_o  = state_q == Done && !alarm_q;
  assign diag_o  = state_q == Diag;

endmodule
