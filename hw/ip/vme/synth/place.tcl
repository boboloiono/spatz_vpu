# SPDX-License-Identifier: SHL-0.51
# Estimate signal RC from cell locations. Keep the ideal clock for comparison.
make_tracks
place_pins -hor_layers metal3 -ver_layers metal4
global_placement -skip_initial_place -density 0.76 -overflow 0.15
write_db global.odb
estimate_parasitics -placement
repair_design -cap_margin 10 -slew_margin 5
detailed_placement
check_placement
estimate_parasitics -placement
write_db placed.odb
