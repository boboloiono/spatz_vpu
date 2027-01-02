# SPDX-License-Identifier: SHL-0.51
# For the Nangate45/Yosys flow, recover LSU bank registers from their Q
# nets. Resize only top-level control gates, preserving arithmetic cells.
set pins_to_fix {}
set fp [open buffered.v r]
set gate ""
while {[gets $fp line] >= 0} {
  if {[regexp {^  DFF\w+ (_[0-9]+_) \(} $line -> name]} {set gate $name}
  if {$gate ne "" && [regexp {\.Q\(\\i_tile_lsu.data_q } $line]} {
    lappend pins_to_fix "$gate/D"
    set gate ""
  }
}
close $fp
if {![llength $pins_to_fix]} {error "No Tile LSU data registers found in buffered.v"}
set points [get_pins $pins_to_fix]
set gates [get_pins -of_objects [get_cells -hierarchical -filter "ref_name =~ CLKGATETST_X*" *] -filter "name == E"]
set vrf [get_ports vrf_wdata_o*]
set destinations [list $points $gates]
if {[info exists ::env(VME_PRIVATE_MAC)] && $::env(VME_PRIVATE_MAC) eq "1"} {
  set scoreboard {}
  set fp [open buffered.v r]
  while {[gets $fp line] >= 0} {
    if {[regexp {^  DFF\w+ (_[0-9]+_) \(} $line -> name]} {set gate $name}
    if {$gate ne "" && [string first "i_controller.i_scoreboard.waiting_q " $line] >= 0 && [string first ".Q(" $line] >= 0} {
      lappend scoreboard "$gate/D"
      set gate ""
    }
  }
  close $fp
  set pending [get_pins $scoreboard]
  lappend destinations $vrf $pending
}
foreach dest $destinations {
  # Optimize both LSU transitions and the rising clock-enable path.
  # Stop once the group has 2 ps of margin or candidates run out.
  set tried [dict create]
  set gate_mode [expr {$dest eq $gates}]
  for {set pass 0} {$pass < 45} {incr pass} {
    report_checks -to $dest -group_count 1 -path_delay max -digits 5 > weak.rpt
    set fp [open weak.rpt r]
    set candidates {}
    unset -nocomplain current
    while {[gets $fp line]>=0} {
      if {[regexp {^\s*([0-9.]+)\s+[0-9.]+\s+[v^] ([_0-9]+)/\w+ \(([A-Z0-9]+)_X([124])\)} $line -> delay cell type size] &&
          $delay > 0.012 && $size < 4 && ![dict exists $tried $cell] &&
          [llength [get_lib_cells -quiet */${type}_X[expr {2*$size}]]] > 0 &&
          [regexp {^(MUX2|OR[234]|AND[234]|NAND[234]|NOR[234]|INV|AOI21|OAI21|AOI22|OAI22|BUF)$} $type]} {
        lappend candidates [list $delay $cell ${type}_X$size ${type}_X[expr {2*$size}]]
      }
      if {[regexp {^\s*(-?[0-9.]+)\s+slack} $line -> slack]} {set current $slack}
    }
    close $fp
    if {![info exists current]} {error "No slack reported in weak.rpt"}
    if {$current >= 0.002 || [llength $candidates] == 0} {break}
    lassign [lindex [lsort -real -decreasing -index 0 $candidates] 0] delay cell old new
    dict set tried $cell 1
    replace_cell $cell $new
    report_checks -to $dest -group_count 1 -path_delay max -digits 5 > trial.rpt
    set fp [open trial.rpt r]
    set trial [read $fp]
    close $fp
    if {![regexp {\s(-?[0-9.]+)\s+slack} $trial -> updated]} {
      error "No slack reported in trial.rpt"
    }
    puts "Control sizing $cell $old -> $new, worst slack $current -> $updated"
    if {$updated < $current} {replace_cell $cell $old}
  }
}
if {[info exists pending]} {report_checks -to $pending -path_delay max -digits 4}
report_design_area
report_checks -to $points -path_delay max -digits 4
report_checks -to $vrf -path_delay max -digits 4
