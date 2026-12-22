// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Simulates the board (rtl/stl_fpga_cmod_a7.sv) from its pins: gives it a
// clock, reads the UART the way a terminal does, and watches the LEDs.
//
// The program is run twice, the second time after a press of BTN0, and has to
// send the same text both times: the RAM is not loaded anew in between, as it
// is not on the board. The text is written to the file named as the first
// argument; what the design itself prints goes to standard output.
//
// Exit status 0: both runs ended with the pass LED on and sent the same text.
//
// One thing is done to the design from outside. The board comes out of
// configuration with its reset active, and a flop with an asynchronous reset
// is then in reset, clock or no clock. Verilator resets such a flop on the
// falling edge of the reset only, and Ibex's own clock stands still while it
// is in reset. So the simulation starts with the reset counter of the board
// at its end, which is no reset, and puts it back to 0 before the first
// clock edge: that is the edge.
//
// With STL_FPGA_NETLIST defined this simulates the netlist of the open-source
// flow instead (sim/xilinx_cells.v), and that is not done: the flops of the
// netlist start with the values they have on the board.

#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>

#include "Vstl_fpga_cmod_a7.h"
#ifndef STL_FPGA_NETLIST
#include "Vstl_fpga_cmod_a7___024root.h"
#endif
#include "verilated.h"

namespace {

const unsigned kClkDiv = 104;  // clock cycles per bit: 12 MHz, 115200 baud
const unsigned long kMaxCycles = 200'000'000;

struct Board {
  std::unique_ptr<Vstl_fpga_cmod_a7> top{new Vstl_fpga_cmod_a7};
  unsigned long cycles = 0;
  std::string text;

  // UART receiver
  bool receiving = false;
  unsigned wait = 0, bits = 0, byte = 0;
  bool framing_error = false;

  void cycle() {
    top->sysclk = 1;
    top->eval();
    top->sysclk = 0;
    top->eval();
    cycles++;

    bool rx = top->uart_rxd_out;
    if (!receiving) {
      if (!rx) {  // start bit
        receiving = true;
        wait = kClkDiv + kClkDiv / 2;  // to the middle of the first data bit
        bits = 0;
        byte = 0;
      }
    } else if (--wait == 0) {
      if (bits < 8) {
        byte |= unsigned(rx) << bits;
        bits++;
        wait = kClkDiv;
      } else {
        if (!rx) framing_error = true;  // the stop bit
        text.push_back(char(byte));
        receiving = false;
      }
    }
  }

  // Runs until the program has reported its result, and the UART has sent
  // what was still on its way. Returns whether the pass LED is on.
  bool run_to_end() {
    text.clear();
    unsigned long start = cycles;
    bool green = false, red = false;
    while (!green && !red) {
      if (cycles - start > kMaxCycles) {
        fprintf(stderr, "error: no result after %lu cycles\n", cycles - start);
        fputs(text.c_str(), stderr);
        exit(1);
      }
      cycle();
      green = top->led & 1;
      red = !top->led0_r;
    }
    for (unsigned i = 0; i < 20 * kClkDiv; i++) cycle();
    return green && !red;
  }

  // Configuration: see the top of this file.
  void power_on() {
    top->btn = 0;
    top->sysclk = 0;
    top->eval();  // the initial values
#ifndef STL_FPGA_NETLIST
    top->rootp->stl_fpga_cmod_a7__DOT__reset_cnt_q = ~0u;
    top->eval();
    top->rootp->stl_fpga_cmod_a7__DOT__reset_cnt_q = 0;
    top->eval();
#endif
  }

  void press_reset() {
    top->btn = 1;
    for (unsigned i = 0; i < 1000; i++) cycle();
    top->btn = 0;
  }
};

}  // namespace

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  if (argc < 2) {
    fprintf(stderr, "usage: %s <file for the text the UART sends>\n", argv[0]);
    return 2;
  }
  Board board;
  board.power_on();

  bool pass_1 = board.run_to_end();
  unsigned long cycles_1 = board.cycles;
  std::string text_1 = board.text;
  FILE *f = fopen(argv[1], "wb");
  if (!f) {
    perror(argv[1]);
    return 2;
  }
  fputs(text_1.c_str(), f);
  fclose(f);

  board.press_reset();
  unsigned long start_2 = board.cycles;
  bool pass_2 = board.run_to_end();

  fprintf(stderr, "after configuration: %s, %lu cycles, %zu characters\n",
          pass_1 ? "pass" : "FAIL", cycles_1, text_1.size());
  fprintf(stderr, "after BTN0: %s, %lu cycles, text %s\n", pass_2 ? "pass" : "FAIL",
          board.cycles - start_2, board.text == text_1 ? "the same" : "DIFFERENT");
  if (board.framing_error) fprintf(stderr, "error: a byte without a stop bit\n");
  if (board.text != text_1) fputs(board.text.c_str(), stderr);

  return pass_1 && pass_2 && board.text == text_1 && !board.framing_error ? 0 : 1;
}
