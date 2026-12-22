// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// What the Xilinx cells do, for simulating the netlist of the open-source
// flow (`make sim-netlist`): only the cells that netlist has, and of the
// block RAM only the one way it is used there. Written from the 7 Series
// library guide (UG953) and memory guide (UG473); not Xilinx's own models.

module IBUF (input I, output O);
  assign O = I;
endmodule

module OBUF (input I, output O);
  assign O = I;
endmodule

module BUFG (input I, output O);
  assign O = I;
endmodule

// The enable counts as it is while the clock is low: a clock pulse is passed
// whole or not at all.
module BUFGCE #(parameter SIM_DEVICE = "7SERIES") (input I, input CE, output O);
  reg en /* verilator clock_enable */;
  always @* if (!I) en = CE;
  assign O = I & en;
endmodule

module INV (input I, output O);
  assign O = ~I;
endmodule

module LUT1 #(parameter [1:0] INIT = '0) (output O, input I0);
  assign O = INIT[{I0}];
endmodule

module LUT2 #(parameter [3:0] INIT = '0) (output O, input I0, I1);
  assign O = INIT[{I1, I0}];
endmodule

module LUT3 #(parameter [7:0] INIT = '0) (output O, input I0, I1, I2);
  assign O = INIT[{I2, I1, I0}];
endmodule

module LUT4 #(parameter [15:0] INIT = '0) (output O, input I0, I1, I2, I3);
  assign O = INIT[{I3, I2, I1, I0}];
endmodule

module LUT5 #(parameter [31:0] INIT = '0) (output O, input I0, I1, I2, I3, I4);
  assign O = INIT[{I4, I3, I2, I1, I0}];
endmodule

module LUT6 #(parameter [63:0] INIT = '0) (output O, input I0, I1, I2, I3, I4, I5);
  assign O = INIT[{I5, I4, I3, I2, I1, I0}];
endmodule

module MUXF7 (input I0, input I1, input S, output O);
  assign O = S ? I1 : I0;
endmodule

module MUXF8 (input I0, input I1, input S, output O);
  assign O = S ? I1 : I0;
endmodule

module CARRY4 (
  output [3:0] CO,
  output [3:0] O,
  input        CI,
  input        CYINIT,
  input  [3:0] DI,
  input  [3:0] S
);
  wire c0 = CI | CYINIT;
  assign CO[0] = S[0] ? c0    : DI[0];
  assign CO[1] = S[1] ? CO[0] : DI[1];
  assign CO[2] = S[2] ? CO[1] : DI[2];
  assign CO[3] = S[3] ? CO[2] : DI[3];
  assign O     = S ^ {CO[2:0], c0};
endmodule

// The flops start from INIT. The netlist gives none to a flop that has a
// reset, and the simulation then takes the reset value; the board holds the
// reset for a while after configuration, so it does not matter there.
module FDCE #(parameter [0:0] INIT = 1'b0) (input C, input CE, input CLR, input D, output reg Q);
  initial Q = INIT;
  always @(posedge C or posedge CLR) begin
    if (CLR) Q <= 1'b0;
    else if (CE) Q <= D;
  end
endmodule

module FDPE #(parameter [0:0] INIT = 1'b1) (input C, input CE, input PRE, input D, output reg Q);
  initial Q = INIT;
  always @(posedge C or posedge PRE) begin
    if (PRE) Q <= 1'b1;
    else if (CE) Q <= D;
  end
endmodule

module FDRE #(parameter [0:0] INIT = 1'b0) (input C, input CE, input R, input D, output reg Q);
  initial Q = INIT;
  always @(posedge C) begin
    if (R) Q <= 1'b0;
    else if (CE) Q <= D;
  end
endmodule

// Block RAM, 36 Kb, as two ports of 16384 words of 2 bits that read the old
// word when they write. Anything else stops the simulation.
module RAMB36E1 #(
  parameter integer DOA_REG = 0,
  parameter integer DOB_REG = 0,
  parameter [71:0]  INIT_A = 72'h0,
  parameter [71:0]  INIT_B = 72'h0,
  parameter         RAM_EXTENSION_A = "NONE",
  parameter         RAM_EXTENSION_B = "NONE",
  parameter         RAM_MODE = "TDP",
  parameter integer READ_WIDTH_A = 0,
  parameter integer READ_WIDTH_B = 0,
  parameter [71:0]  SRVAL_A = 72'h0,
  parameter [71:0]  SRVAL_B = 72'h0,
  parameter         WRITE_MODE_A = "WRITE_FIRST",
  parameter         WRITE_MODE_B = "WRITE_FIRST",
  parameter integer WRITE_WIDTH_A = 0,
  parameter integer WRITE_WIDTH_B = 0,
  parameter [255:0] INITP_00 = 256'h0,
  parameter [255:0] INITP_01 = 256'h0,
  parameter [255:0] INITP_02 = 256'h0,
  parameter [255:0] INITP_03 = 256'h0,
  parameter [255:0] INITP_04 = 256'h0,
  parameter [255:0] INITP_05 = 256'h0,
  parameter [255:0] INITP_06 = 256'h0,
  parameter [255:0] INITP_07 = 256'h0,
  parameter [255:0] INITP_08 = 256'h0,
  parameter [255:0] INITP_09 = 256'h0,
  parameter [255:0] INITP_0A = 256'h0,
  parameter [255:0] INITP_0B = 256'h0,
  parameter [255:0] INITP_0C = 256'h0,
  parameter [255:0] INITP_0D = 256'h0,
  parameter [255:0] INITP_0E = 256'h0,
  parameter [255:0] INITP_0F = 256'h0,
  parameter [255:0] INIT_00 = 256'h0,
  parameter [255:0] INIT_01 = 256'h0,
  parameter [255:0] INIT_02 = 256'h0,
  parameter [255:0] INIT_03 = 256'h0,
  parameter [255:0] INIT_04 = 256'h0,
  parameter [255:0] INIT_05 = 256'h0,
  parameter [255:0] INIT_06 = 256'h0,
  parameter [255:0] INIT_07 = 256'h0,
  parameter [255:0] INIT_08 = 256'h0,
  parameter [255:0] INIT_09 = 256'h0,
  parameter [255:0] INIT_0A = 256'h0,
  parameter [255:0] INIT_0B = 256'h0,
  parameter [255:0] INIT_0C = 256'h0,
  parameter [255:0] INIT_0D = 256'h0,
  parameter [255:0] INIT_0E = 256'h0,
  parameter [255:0] INIT_0F = 256'h0,
  parameter [255:0] INIT_10 = 256'h0,
  parameter [255:0] INIT_11 = 256'h0,
  parameter [255:0] INIT_12 = 256'h0,
  parameter [255:0] INIT_13 = 256'h0,
  parameter [255:0] INIT_14 = 256'h0,
  parameter [255:0] INIT_15 = 256'h0,
  parameter [255:0] INIT_16 = 256'h0,
  parameter [255:0] INIT_17 = 256'h0,
  parameter [255:0] INIT_18 = 256'h0,
  parameter [255:0] INIT_19 = 256'h0,
  parameter [255:0] INIT_1A = 256'h0,
  parameter [255:0] INIT_1B = 256'h0,
  parameter [255:0] INIT_1C = 256'h0,
  parameter [255:0] INIT_1D = 256'h0,
  parameter [255:0] INIT_1E = 256'h0,
  parameter [255:0] INIT_1F = 256'h0,
  parameter [255:0] INIT_20 = 256'h0,
  parameter [255:0] INIT_21 = 256'h0,
  parameter [255:0] INIT_22 = 256'h0,
  parameter [255:0] INIT_23 = 256'h0,
  parameter [255:0] INIT_24 = 256'h0,
  parameter [255:0] INIT_25 = 256'h0,
  parameter [255:0] INIT_26 = 256'h0,
  parameter [255:0] INIT_27 = 256'h0,
  parameter [255:0] INIT_28 = 256'h0,
  parameter [255:0] INIT_29 = 256'h0,
  parameter [255:0] INIT_2A = 256'h0,
  parameter [255:0] INIT_2B = 256'h0,
  parameter [255:0] INIT_2C = 256'h0,
  parameter [255:0] INIT_2D = 256'h0,
  parameter [255:0] INIT_2E = 256'h0,
  parameter [255:0] INIT_2F = 256'h0,
  parameter [255:0] INIT_30 = 256'h0,
  parameter [255:0] INIT_31 = 256'h0,
  parameter [255:0] INIT_32 = 256'h0,
  parameter [255:0] INIT_33 = 256'h0,
  parameter [255:0] INIT_34 = 256'h0,
  parameter [255:0] INIT_35 = 256'h0,
  parameter [255:0] INIT_36 = 256'h0,
  parameter [255:0] INIT_37 = 256'h0,
  parameter [255:0] INIT_38 = 256'h0,
  parameter [255:0] INIT_39 = 256'h0,
  parameter [255:0] INIT_3A = 256'h0,
  parameter [255:0] INIT_3B = 256'h0,
  parameter [255:0] INIT_3C = 256'h0,
  parameter [255:0] INIT_3D = 256'h0,
  parameter [255:0] INIT_3E = 256'h0,
  parameter [255:0] INIT_3F = 256'h0,
  parameter [255:0] INIT_40 = 256'h0,
  parameter [255:0] INIT_41 = 256'h0,
  parameter [255:0] INIT_42 = 256'h0,
  parameter [255:0] INIT_43 = 256'h0,
  parameter [255:0] INIT_44 = 256'h0,
  parameter [255:0] INIT_45 = 256'h0,
  parameter [255:0] INIT_46 = 256'h0,
  parameter [255:0] INIT_47 = 256'h0,
  parameter [255:0] INIT_48 = 256'h0,
  parameter [255:0] INIT_49 = 256'h0,
  parameter [255:0] INIT_4A = 256'h0,
  parameter [255:0] INIT_4B = 256'h0,
  parameter [255:0] INIT_4C = 256'h0,
  parameter [255:0] INIT_4D = 256'h0,
  parameter [255:0] INIT_4E = 256'h0,
  parameter [255:0] INIT_4F = 256'h0,
  parameter [255:0] INIT_50 = 256'h0,
  parameter [255:0] INIT_51 = 256'h0,
  parameter [255:0] INIT_52 = 256'h0,
  parameter [255:0] INIT_53 = 256'h0,
  parameter [255:0] INIT_54 = 256'h0,
  parameter [255:0] INIT_55 = 256'h0,
  parameter [255:0] INIT_56 = 256'h0,
  parameter [255:0] INIT_57 = 256'h0,
  parameter [255:0] INIT_58 = 256'h0,
  parameter [255:0] INIT_59 = 256'h0,
  parameter [255:0] INIT_5A = 256'h0,
  parameter [255:0] INIT_5B = 256'h0,
  parameter [255:0] INIT_5C = 256'h0,
  parameter [255:0] INIT_5D = 256'h0,
  parameter [255:0] INIT_5E = 256'h0,
  parameter [255:0] INIT_5F = 256'h0,
  parameter [255:0] INIT_60 = 256'h0,
  parameter [255:0] INIT_61 = 256'h0,
  parameter [255:0] INIT_62 = 256'h0,
  parameter [255:0] INIT_63 = 256'h0,
  parameter [255:0] INIT_64 = 256'h0,
  parameter [255:0] INIT_65 = 256'h0,
  parameter [255:0] INIT_66 = 256'h0,
  parameter [255:0] INIT_67 = 256'h0,
  parameter [255:0] INIT_68 = 256'h0,
  parameter [255:0] INIT_69 = 256'h0,
  parameter [255:0] INIT_6A = 256'h0,
  parameter [255:0] INIT_6B = 256'h0,
  parameter [255:0] INIT_6C = 256'h0,
  parameter [255:0] INIT_6D = 256'h0,
  parameter [255:0] INIT_6E = 256'h0,
  parameter [255:0] INIT_6F = 256'h0,
  parameter [255:0] INIT_70 = 256'h0,
  parameter [255:0] INIT_71 = 256'h0,
  parameter [255:0] INIT_72 = 256'h0,
  parameter [255:0] INIT_73 = 256'h0,
  parameter [255:0] INIT_74 = 256'h0,
  parameter [255:0] INIT_75 = 256'h0,
  parameter [255:0] INIT_76 = 256'h0,
  parameter [255:0] INIT_77 = 256'h0,
  parameter [255:0] INIT_78 = 256'h0,
  parameter [255:0] INIT_79 = 256'h0,
  parameter [255:0] INIT_7A = 256'h0,
  parameter [255:0] INIT_7B = 256'h0,
  parameter [255:0] INIT_7C = 256'h0,
  parameter [255:0] INIT_7D = 256'h0,
  parameter [255:0] INIT_7E = 256'h0,
  parameter [255:0] INIT_7F = 256'h0
) (
  input             CLKARDCLK,
  input             CLKBWRCLK,
  input             ENARDEN,
  input             ENBWREN,
  input             REGCEAREGCE,
  input             REGCEB,
  input             RSTRAMARSTRAM,
  input             RSTRAMB,
  input             RSTREGARSTREG,
  input             RSTREGB,
  input      [15:0] ADDRARDADDR,
  input      [15:0] ADDRBWRADDR,
  input      [31:0] DIADI,
  input      [31:0] DIBDI,
  input      [3:0]  DIPADIP,
  input      [3:0]  DIPBDIP,
  input      [3:0]  WEA,
  input      [7:0]  WEBWE,
  output reg [31:0] DOADO,
  output reg [31:0] DOBDO,
  output     [3:0]  DOPADOP,
  output     [3:0]  DOPBDOP
);

  // The data bits in the order of their addresses: INIT_00 has the first 256.
  localparam [32767:0] Init = {
    INIT_7F, INIT_7E, INIT_7D, INIT_7C, INIT_7B, INIT_7A, INIT_79, INIT_78,
    INIT_77, INIT_76, INIT_75, INIT_74, INIT_73, INIT_72, INIT_71, INIT_70,
    INIT_6F, INIT_6E, INIT_6D, INIT_6C, INIT_6B, INIT_6A, INIT_69, INIT_68,
    INIT_67, INIT_66, INIT_65, INIT_64, INIT_63, INIT_62, INIT_61, INIT_60,
    INIT_5F, INIT_5E, INIT_5D, INIT_5C, INIT_5B, INIT_5A, INIT_59, INIT_58,
    INIT_57, INIT_56, INIT_55, INIT_54, INIT_53, INIT_52, INIT_51, INIT_50,
    INIT_4F, INIT_4E, INIT_4D, INIT_4C, INIT_4B, INIT_4A, INIT_49, INIT_48,
    INIT_47, INIT_46, INIT_45, INIT_44, INIT_43, INIT_42, INIT_41, INIT_40,
    INIT_3F, INIT_3E, INIT_3D, INIT_3C, INIT_3B, INIT_3A, INIT_39, INIT_38,
    INIT_37, INIT_36, INIT_35, INIT_34, INIT_33, INIT_32, INIT_31, INIT_30,
    INIT_2F, INIT_2E, INIT_2D, INIT_2C, INIT_2B, INIT_2A, INIT_29, INIT_28,
    INIT_27, INIT_26, INIT_25, INIT_24, INIT_23, INIT_22, INIT_21, INIT_20,
    INIT_1F, INIT_1E, INIT_1D, INIT_1C, INIT_1B, INIT_1A, INIT_19, INIT_18,
    INIT_17, INIT_16, INIT_15, INIT_14, INIT_13, INIT_12, INIT_11, INIT_10,
    INIT_0F, INIT_0E, INIT_0D, INIT_0C, INIT_0B, INIT_0A, INIT_09, INIT_08,
    INIT_07, INIT_06, INIT_05, INIT_04, INIT_03, INIT_02, INIT_01, INIT_00
  };

  reg [1:0] mem [0:16383];

  integer i;
  initial begin
    if (RAM_MODE != "TDP" || READ_WIDTH_A != 2 || READ_WIDTH_B != 2 ||
        (WRITE_WIDTH_A != 2 && WRITE_WIDTH_A != 0) || (WRITE_WIDTH_B != 2 && WRITE_WIDTH_B != 0) ||
        WRITE_MODE_A != "READ_FIRST" || WRITE_MODE_B != "READ_FIRST" ||
        DOA_REG != 0 || DOB_REG != 0) begin
      $display("error: %m: a block RAM this model does not describe");
      $finish;
    end
    for (i = 0; i < 16384; i = i + 1) mem[i] = Init[2*i +: 2];
    DOADO = 32'h0;
    DOBDO = 32'h0;
  end

  // A word of 2 bits is addressed by bits 14 to 1; bit 15 is for cascading.
  always @(posedge CLKARDCLK) begin
    if (ENARDEN) begin
      DOADO[1:0] <= mem[ADDRARDADDR[14:1]];
      if (WEA[0] && WRITE_WIDTH_A != 0) mem[ADDRARDADDR[14:1]] <= DIADI[1:0];
    end
  end

  always @(posedge CLKBWRCLK) begin
    if (ENBWREN) begin
      DOBDO[1:0] <= mem[ADDRBWRADDR[14:1]];
      if (WEBWE[0] && WRITE_WIDTH_B != 0) mem[ADDRBWRADDR[14:1]] <= DIBDI[1:0];
    end
  end

  assign DOPADOP = 4'h0;
  assign DOPBDOP = 4'h0;

endmodule
