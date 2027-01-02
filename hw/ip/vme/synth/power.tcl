# SPDX-License-Identifier: SHL-0.51
# Use one explicitly selected activity window per placed database.
read_liberty ng.lib
read_db placed.odb
create_clock -name core -period 1.05263 [get_ports clk_i]
set_load 5 [all_outputs]
set_wire_rc -signal -layer metal3
estimate_parasitics -placement
source activity.tcl
report_power -digits 6
