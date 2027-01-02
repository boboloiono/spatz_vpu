#!/usr/bin/env bash
# SPDX-License-Identifier: SHL-0.51
# Run in an empty build directory. Pass the dependency checkout and Liberty paths.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=${VME_SRC:-"$here/../src"}
deps=${1:?Pass the Bender .bender/git/checkouts directory}
lib=${2:?Pass the Nangate45 typical Liberty file}
common=("$deps"/common_cells-*/src)
fpnew=("$deps"/fpnew-*/src)
tech=("$deps"/tech_cells_generic-*/src)
[[ ${#common[@]} == 1 && ${#fpnew[@]} == 1 && ${#tech[@]} == 1 ]] || {
  echo 'Expected one checkout of each dependency' >&2
  exit 1
}
ln -s "$(realpath "$lib")" ng.lib
top=${VME_TOP:-compute_array}
rtl=("$src"/{tile_address_decoder,local_accumulator,compute_array}.sv)
case "$top" in
  compute_array) ;;
  tile_lsu) rtl=("$src/tile_lsu.sv") ;;
  vme)
    rtl+=("$src"/{mac_scheduler,mover,tile_lsu,tile_scoreboard,vme_controller,vme}.sv)
    ;;
  *) echo "Unsupported VME_TOP: $top" >&2; exit 1 ;;
esac
printf '%s\n' "$top" > design.top
defines=()
if [[ ${VME_PRIVATE_MAC:-0} == 1 ]]; then defines+=(-DVME_PRIVATE_MAC); fi
sv2v "${defines[@]}" -DVERILATOR --top="$top" -DSYNTHESIS "-I$common/../include" \
  "$common/cf_math_pkg.sv" "$fpnew/fpnew_pkg.sv" "$tech/rtl/tc_clk.sv" \
  "$common"/{lzc,rr_arb_tree,spill_register,spill_register_flushable,stream_arbiter,stream_arbiter_flushable,stream_fifo,fifo_v3}.sv \
  "$fpnew"/{fpnew_classifier,fpnew_rounding}.sv "$src/vme_pkg.sv" "$src"/ope/*.sv \
  "${rtl[@]}" |
  sed '/^module tc_clk_gating /,/^endmodule/d' >array.v
cp "$here"/{gate,map,fa}.v .
if [[ $top == tile_lsu ]]; then
  cp "$here/tile_lsu.ys" map.ys
else
  sed "s/compute_array/$top/g" "$here/${FLOW:-area}.ys" > map.ys
fi
yosys -s map.ys >synth.log
grep 'Chip area' synth.log
sta -no_init -exit "$here/array.tcl" >timing.log
grep -E 'data arrival time|worst slack' timing.log
