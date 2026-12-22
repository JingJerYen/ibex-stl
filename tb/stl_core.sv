// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The Ibex core as the software test library assumes it is integrated.
//
// This file is the statement of those assumptions, and it is read twice: by
// the simulator, as part of the testbench, and by the fault analysis, which
// takes it as the whole world the core lives in.
//
//   - The configuration is one of those in Ibex's ibex_configs.yaml. The
//     Makefile and the flow pass each of its fields as a macro IBEX_CFG_*.
//     There is no instruction cache and there are no security features: what
//     those need is tied off below.
//   - The inputs tied to a constant here are static in the system the core is
//     used in. The analysis takes them as constants: a fault that only shows
//     when one of them changes is counted as having no effect.
//   - Debug is off: the debug request is one of those inputs. A system in
//     the field does not let a debugger halt the core, and a program cannot
//     get into debug mode by itself, so the logic that only works in debug
//     mode never does anything.
//   - The inputs that are ports here can do anything. That includes the
//     interrupts, also while a test that does not use them runs.
//   - The outputs that are ports here are the observation points: a fault
//     that cannot reach any of them cannot be seen from outside the core. The
//     outputs left unconnected are not watched by anything.

module stl_core #(
  // The first instruction executed is at BootAddr + 0x80.
  parameter logic [31:0] BootAddr = 32'h0010_0000
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  output logic        instr_req_o,
  input  logic        instr_gnt_i,
  input  logic        instr_rvalid_i,
  output logic [31:0] instr_addr_o,
  input  logic [31:0] instr_rdata_i,
  input  logic        instr_err_i,

  output logic        data_req_o,
  input  logic        data_gnt_i,
  input  logic        data_rvalid_i,
  output logic        data_we_o,
  output logic [3:0]  data_be_o,
  output logic [31:0] data_addr_o,
  output logic [31:0] data_wdata_o,
  input  logic [31:0] data_rdata_i,
  input  logic        data_err_i,

  input  logic        irq_software_i,
  input  logic        irq_timer_i,
  input  logic        irq_external_i,
  input  logic [14:0] irq_fast_i,
  input  logic        irq_nm_i,

  output logic        core_sleep_o,
  output logic        alert_minor_o,
  output logic        alert_major_internal_o,
  output logic        alert_major_bus_o,
  output logic        double_fault_seen_o
);

  ibex_top #(
    .BaseIsa          (`IBEX_CFG_BaseIsa),
    .PMPEnable        (`IBEX_CFG_PMPEnable),
    .PMPGranularity   (`IBEX_CFG_PMPGranularity),
    .PMPNumRegions    (`IBEX_CFG_PMPNumRegions),
    .MHPMCounterNum   (`IBEX_CFG_MHPMCounterNum),
    .MHPMCounterWidth (`IBEX_CFG_MHPMCounterWidth),
    .RV32E            (`IBEX_CFG_RV32E),
    .RV32M            (`IBEX_CFG_RV32M),
    .RV32B            (`IBEX_CFG_RV32B),
    .RV32ZC           (`IBEX_CFG_RV32ZC),
    .RegFile          (`IBEX_CFG_RegFile),
    .BranchTargetALU  (`IBEX_CFG_BranchTargetALU),
    .WritebackStage   (`IBEX_CFG_WritebackStage),
    .ICache           (`IBEX_CFG_ICache),
    .ICacheECC        (`IBEX_CFG_ICacheECC),
    .ICacheScramble   (`IBEX_CFG_ICacheScramble),
    .BranchPredictor  (`IBEX_CFG_BranchPredictor),
    .DbgTriggerEn     (`IBEX_CFG_DbgTriggerEn),
    .DbgHwBreakNum    (`IBEX_CFG_DbgHwBreakNum),
    .SecureIbex       (`IBEX_CFG_SecureIbex),
    .DmBaseAddr       (32'h0010_0000),
    .DmAddrMask       (32'h0000_0003),
    .DmHaltAddr       (32'h0010_0000),
    .DmExceptionAddr  (32'h0010_0000)
  ) u_top (
    .clk_i,
    .rst_ni,

    .test_en_i                (1'b0),
    .scan_rst_ni              (1'b1),
    .ram_cfg_icache_tag_i     ('{default: prim_ram_1p_pkg::RAM_1P_CFG_REQ_DEFAULT}),
    .ram_cfg_icache_tag_o     (),
    .ram_cfg_icache_data_i    ('{default: prim_ram_1p_pkg::RAM_1P_CFG_REQ_DEFAULT}),
    .ram_cfg_icache_data_o    (),

    .cheriot_enable_i         (ibex_pkg::IbexMuBiOff),
    .cheriot_enable_shadow_i  (ibex_pkg::IbexMuBiOff),
    .cheriot_enable_cmp_i     (ibex_pkg::IbexMuBiOff),

    .hart_id_i                (32'b0),
    .boot_addr_i              (BootAddr),
    .trvk_heap_base_addr_i    (32'b0),

    .instr_req_o              (instr_req_o),
    .instr_gnt_i              (instr_gnt_i),
    .instr_rvalid_i           (instr_rvalid_i),
    .instr_addr_o             (instr_addr_o),
    .instr_rdata_i            (instr_rdata_i),
    .instr_rdata_intg_i       ('0),
    .instr_err_i              (instr_err_i),

    .data_req_o               (data_req_o),
    .data_gnt_i               (data_gnt_i),
    .data_rvalid_i            (data_rvalid_i),
    .data_we_o                (data_we_o),
    .data_be_o                (data_be_o),
    .data_addr_o              (data_addr_o),
    .data_wdata_o             (data_wdata_o),
    .data_wdata_intg_o        (),
    .data_tag_o               (),
    .data_rdata_i             (data_rdata_i),
    .data_rdata_intg_i        ('0),
    .data_tag_i               (ibex_pkg::IbexMuBiOff),
    .data_err_i               (data_err_i),

    .trvk_revbm_req_o         (),
    .trvk_revbm_gnt_i         (1'b0),
    .trvk_revbm_rvalid_i      (1'b0),
    .trvk_revbm_addr_o        (),
    .trvk_revbm_rdata_i       ('0),
    .trvk_revbm_rdata_intg_i  ('0),
    .trvk_revbm_err_i         (1'b0),

    .irq_software_i           (irq_software_i),
    .irq_timer_i              (irq_timer_i),
    .irq_external_i           (irq_external_i),
    .irq_fast_i               (irq_fast_i),
    .irq_nm_i                 (irq_nm_i),

    .scramble_key_valid_i     ('0),
    .scramble_key_i           ('0),
    .scramble_nonce_i         ('0),
    .scramble_req_o           (),

    .debug_req_i              (1'b0),
    .crash_dump_o             (),
    .double_fault_seen_o      (double_fault_seen_o),

    .fetch_enable_i           (ibex_pkg::IbexMuBiOn),
    .mcounteren_writable_i    (ibex_pkg::IbexMuBiOn),
    .alert_minor_o            (alert_minor_o),
    .alert_major_internal_o   (alert_major_internal_o),
    .alert_major_bus_o        (alert_major_bus_o),
    .core_sleep_o             (core_sleep_o),

    .lockstep_cmp_en_o        (),

    .data_req_shadow_o        (),
    .data_we_shadow_o         (),
    .data_be_shadow_o         (),
    .data_addr_shadow_o       (),
    .data_wdata_shadow_o      (),
    .data_wdata_intg_shadow_o (),
    .instr_req_shadow_o       (),
    .instr_addr_shadow_o      (),
    .trvk_revbm_req_shadow_o  (),
    .trvk_revbm_addr_shadow_o ()
  );

endmodule
