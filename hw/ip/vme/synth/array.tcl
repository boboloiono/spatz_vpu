# SPDX-License-Identifier: SHL-0.51
read_liberty ng.lib
read_verilog array-map.v
set top compute_array
if {[file exists design.top]} {
  set fd [open design.top r]
  gets $fd top
  close $fd
}
link_design $top
create_clock -name core -period 1.05263 [get_ports clk_i]
set_input_delay 0.1 -clock core [all_inputs]
set_output_delay 0.1 -clock core [all_outputs]
set_load 5 [all_outputs]
set_false_path -from [get_ports rst_ni]
report_checks -path_delay max -digits 4
report_worst_slack -max
exit
