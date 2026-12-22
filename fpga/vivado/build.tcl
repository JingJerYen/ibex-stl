# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Builds the bitstream with Vivado, from a package that `make -C fpga package`
# wrote: this file, sources.tcl, the sources and the program are in it, and
# nothing else is needed.
#
#   vivado -mode batch -source build.tcl
#
# Everything it writes goes to output/ next to this file:
#   stl_fpga_cmod_a7.bit   the bitstream
#   timing.rpt             look for WNS: it must not be negative
#   utilization.rpt, drc.rpt
#
# It stops with an error if the timing is not met, or if the program did not
# get into the block RAM.

set here [file dirname [file normalize [info script]]]
# The program is read by $readmemh under the name it has here.
cd $here

set top  stl_fpga_cmod_a7
set part xc7a35tcpg236-1
if {[info exists ::env(STL_FPGA_PART)]} { set part $::env(STL_FPGA_PART) }
set out  $here/output
file mkdir $out

if {![file exists stl_fpga.vmem]} { error "stl_fpga.vmem, the program, is not in $here" }

# sv_files (in the order they have to be read), v_files and include_dirs
source $here/sources.tcl

read_verilog -sv $sv_files
read_verilog $v_files
read_xdc cmod_a7.xdc

synth_design -top $top -part $part -include_dirs $include_dirs -verilog_define SYNTHESIS=1

# What the board is, which is not for the constraints file: the open-source
# flow reads that too and does not know these.
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

# The program must be in the block RAM. If $readmemh did not find its file,
# Vivado says so in a warning and builds a system that does nothing.
set rams [get_cells -hierarchical -filter {PRIMITIVE_TYPE =~ BMEM.*.*}]
if {[llength $rams] == 0} { error "the RAM did not become block RAM" }
set loaded 0
foreach ram $rams {
  if {![string match {*h0000000000000000000000000000000000000000000000000000000000000000} \
        [get_property INIT_00 $ram]]} { set loaded 1 }
}
if {!$loaded} { error "the block RAM is empty: stl_fpga.vmem was not read" }
puts "block RAM: [llength $rams] primitives, with the program in them"

opt_design
place_design
phys_opt_design
route_design

report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/utilization.rpt
report_drc            -file $out/drc.rpt

set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "timing: worst setup slack $wns ns, worst hold slack $whs ns"
if {$wns < 0 || $whs < 0} { error "the timing is not met; see $out/timing.rpt" }

write_bitstream -force $out/$top.bit
puts "wrote $out/$top.bit"
