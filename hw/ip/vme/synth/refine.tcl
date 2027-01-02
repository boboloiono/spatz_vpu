# SPDX-License-Identifier: SHL-0.51
# Repair residual control loads after legalization moved the original sinks.
read_liberty ng.lib
read_db placed.odb
create_clock -name core -period 1.05263 [get_ports clk_i]
set_input_delay 0.1 -clock core [all_inputs]
set_output_delay 0.1 -clock core [all_outputs]
set_load 5 [all_outputs]
set_false_path -from [get_ports rst_ni]
set_max_fanout 24 [current_design]
set_wire_rc -signal -layer metal3
estimate_parasitics -placement
source [file join $::env(VME_SYNTH_DIR) repair_loads.tcl]
detailed_placement
check_placement
estimate_parasitics -placement
write_db refined.odb
report_design_area
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
report_tns -digits 4
report_check_types -max_fanout -max_capacitance -max_slew -violators > refined.rpt
report_checks -path_delay max -group_count 150000 -slack_max 0 -format end -digits 4 > refined_setup.rpt
