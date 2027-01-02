set libdir $::env(NANGATE45_LEF)
read_lef $libdir/Nangate45_tech.lef
read_lef $libdir/Nangate45_stdcell.lef
read_liberty ng.lib
read_verilog buffered.v
set top compute_array
if {[file exists design.top]} {
  set fd [open design.top r]
  gets $fd top
  close $fd
}
link_design $top
initialize_floorplan -die_area {0 0 1600 1600} -core_area {10 10 1590 1590} -site FreePDK45_38x28_10R_NP_162NW_34O
create_clock -name core -period 1.05263 [get_ports clk_i]
set_input_delay 0.1 -clock core [all_inputs]
set_output_delay 0.1 -clock core [all_outputs]
set_load 5 [all_outputs]
set_false_path -from [get_ports rst_ni]
set_max_fanout 24 [current_design]
set_wire_rc -signal -layer metal3
report_design_area
repair_design
if {$top eq "vme" && [info exists ::env(VME_SIZE_CONTROL)] && $::env(VME_SIZE_CONTROL) eq "1"} {
  source [file join $::env(VME_SYNTH_DIR) size_control.tcl]
  # Placement performs its own RC-aware repair after cell spreading.
  if {[info exists ::env(VME_BUFFER_RESET)] && $::env(VME_BUFFER_RESET) eq "1" &&
      (![info exists ::env(VME_PLACE)] || $::env(VME_PLACE) ne "1")} {
    source [file join $::env(VME_SYNTH_DIR) repair_loads.tcl]
  }
}
set_wire_rc -signal -layer metal3
report_design_area
if {[info exists ::env(VME_PLACE)] && $::env(VME_PLACE) eq "1"} {
  source [file join $::env(VME_SYNTH_DIR) place.tcl]
  report_design_area
}
set latch_types {DLL DLH CLKGATETST}
if {$top eq "tile_lsu"} { set latch_types {} }
foreach cell $latch_types {
  set pin D
  if {$cell == "CLKGATETST"} { set pin E }
  set endpoints [get_pins -of_objects [get_cells -hierarchical -filter "ref_name =~ ${cell}_X*" *] -filter "name == $pin"]
  puts "$cell endpoints [llength $endpoints]"
  if {![llength $endpoints]} { error "Missing $cell endpoints" }
  report_checks -to $endpoints -path_delay min_max -digits 4
}
report_checks -path_delay min_max -digits 4 -fields {fanout slew capacitance}
report_worst_slack -max -digits 4
report_tns -digits 4
report_worst_slack -min -digits 4
if {$top eq "compute_array"} {
  foreach port {t2v_data_o tile_rdata_o} {
    report_checks -to [get_ports $port*] -path_delay max -digits 4 -fields {fanout slew capacitance}
  }
}
if {$top eq "vme" && [info exists ::env(VME_ARITH_REPORT)] && $::env(VME_ARITH_REPORT) eq "1"} {
  source [file join $::env(VME_SYNTH_DIR) arithmetic_paths.tcl]
}
report_check_types -max_fanout -max_capacitance -max_slew
report_check_types -violators -max_fanout -max_capacitance -max_slew > electrical.rpt
if {[info exists ::env(VME_ENDPOINT_REPORT)]} {
  report_checks -path_delay max -group_count 150000 -slack_max 0 -format end -digits 4 > violations.rpt
}
exit
