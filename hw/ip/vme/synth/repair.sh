#!/usr/bin/env bash
# SPDX-License-Identifier: SHL-0.51
# Run from the build directory produced by run.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
export NANGATE45_LEF=${1:?Pass the Nangate45 LEF directory}
top=compute_array
if [[ -f design.top ]]; then read -r top < design.top; fi
[[ $top == compute_array || $top == vme || $top == tile_lsu ]] || exit 1
yosys -p 'read_liberty -lib ng.lib; read_verilog array-map.v; hierarchy -check -top '"$top"'; write_json mapped.json' >buffer.log
python3 "$here/buffer_fanout.py" mapped.json buffered.json >>buffer.log
yosys -p 'read_json buffered.json; hierarchy -check -top '"$top"'; check -assert; write_verilog -noattr -noexpr buffered.v' >>buffer.log
export VME_SYNTH_DIR="$here"
openroad -threads "${OPENROAD_THREADS:-1}" -no_init -exit "$here/repair.tcl" >repair.log 2>&1
grep -E 'Design area|endpoints|slack \(|worst slack|^tns' repair.log
