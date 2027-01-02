# SPDX-License-Identifier: SHL-0.51
# Separate paths starting, ending and entirely within each arithmetic unit.
set fma {}
set dot {}
set regs [get_cells -hierarchical -filter "ref_name =~ DFF*" *]
foreach c $regs {
  set n [get_full_name $c]
  if {[string match "*gen_fma32.i_fma32/*" $n]} {lappend fma $c}
  if {[string match "*i_sdotp16.gen_optimized.i_optimized/*" $n]} {lappend dot $c}
}
foreach kind {fma dot} {
  set r [set $kind]
  puts "CLASS $kind [llength $r]"
  if {[llength $r]} {
    report_checks -from $r -path_delay max -digits 4
    report_checks -to $r -path_delay max -digits 4
    report_checks -from $r -to $r -path_delay max -digits 4
  }
}
