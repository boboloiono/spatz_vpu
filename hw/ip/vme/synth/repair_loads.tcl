# SPDX-License-Identifier: SHL-0.51
# Handle remaining overloaded top-level Nangate45 control outputs.
report_check_types -max_capacitance -violators > loads.rpt
set fp [open loads.rpt r]
while {[gets $fp line] >= 0} {
  if {![regexp {^\s*(_[0-9]+_)/ZN\s+.*VIOLATED} $line -> inst]} {continue}
  set kind [get_property [get_cells $inst] ref_name]
  if {[regexp {^(AOI221|AOI211|NOR3|NOR4|OAI33)_X[124]$} $kind]} {
    # Isolate the output without changing the original logic function.
    set pin $inst/ZN
    set net [get_full_name [get_nets -of_objects [get_pins $pin]]]
    set buf load_buf$inst
    set stub load_stub$inst
    make_instance $buf BUF_X4
    set block [ord::get_db_block]
    set driver [$block findInst $inst]
    if {[$driver isPlaced]} {
      set added [$block findInst $buf]
      lassign [$driver getLocation] x y
      $added setLocation $x $y
      $added setPlacementStatus PLACED
    }
    make_net $stub
    disconnect_pin $net $pin
    connect_pin $stub $pin
    connect_pin $stub $buf/A
    connect_pin $net $buf/Z
  }
}
close $fp
