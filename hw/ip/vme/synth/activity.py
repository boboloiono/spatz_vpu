#!/usr/bin/env python3
# SPDX-License-Identifier: SHL-0.51
"""Convert scalar Questa VME port activity into OpenSTA input constraints."""
import argparse
import collections
import re
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("vcd", type=argparse.FileType())
parser.add_argument("--start", type=int, required=True, help="first VCD tick, inclusive")
parser.add_argument("--period", type=int, required=True, help="VCD ticks per clock")
parser.add_argument("--cycles", type=int, required=True)
args = parser.parse_args()
if min(args.period, args.cycles) <= 0:
    parser.error("period and cycles must be positive")
start = args.start
duration = args.cycles * args.period
stop = start + duration
signals = {}
values = {}
last = collections.defaultdict(lambda: start)
high = collections.Counter()
edges = collections.Counter()
unknown = collections.Counter()


def integrate(code, now):
    elapsed = now - last[code]
    old = values.get(code)
    if old == "1":
        high[code] += elapsed
    elif old != "0":
        unknown[code] += elapsed
    last[code] = now


now = 0
for line in args.vcd:
    if line.startswith("$var "):
        _, _, width, code, name, *suffix = line.split()
        if name == "clk_i" or not name.endswith(("_i", "_ni", "_clk")):
            continue
        if width != "1" or not re.fullmatch(r"\w+", name):
            sys.exit("Expected scalar Questa input declarations")
        if suffix[0] != "$end":
            if not re.fullmatch(r"\[\d+\]", suffix[0]):
                sys.exit("Unsupported port index")
            name += suffix[0]
        signals[code] = name
    elif line.startswith("#"):
        now = int(line[1:])
        if now >= stop:
            break
    elif line[0] in "01xz":
        code = line[1:].strip()
        if code not in signals:
            continue
        if now >= start:
            integrate(code, now)
            if (values.get(code) == "1") != (line[0] == "1"):
                edges[code] += 1
        values[code] = line[0]
if now < stop or "req_valid_i" not in signals.values():
    sys.exit("Incomplete trace or missing VME ports")
# Annotate enables, letting STA propagate the clock through each ICG.
gates = {
    "operand_clk": "i_operand_clk_gate",
    "fpu_clk": "i_fpu_clk_gate",
    "fma32_clk": "gen_mac_clocks.gen_single.i_gate",
    "sdotp_clk": "gen_mac_clocks.i_sdotp_gate",
    "result_clk": "gen_result_clock.i_gate",
}
groups = collections.defaultdict(list)
for code, name in signals.items():
    integrate(code, stop)
    if name.endswith("_clk"):
        print(name, edges[code], "edges", file=sys.stderr)
        if name in gates:
            pin = f"i_compute_array.{gates[name]}/gate/E"
            print(f"set gate [get_pins -quiet {{{pin}}}]")
            print('if {[llength $gate]} {')
            print(f"  set_power_activity -pins {{{pin}}} -activity 0 -duty {edges[code]/(2*args.cycles):.10g}")
            print('} else { puts "Absent gate ' + pin + '" }')
        continue
    groups[edges[code], high[code]].append(name)
print("set annotated 0")
for (count, ticks), names in sorted(groups.items()):
    print("set ports [get_ports {" + " ".join(sorted(names)) + "}]")
    print("incr annotated [llength $ports]")
    print(f"set_power_activity -input_ports $ports -activity {count/args.cycles:.10g} "
          f"-duty {ticks/duration:.10g}")
print('if {$annotated != [llength [all_inputs]] - 1} {error "Incomplete VME input coverage"}')
print('puts "VME annotated inputs $annotated"')
print("Unknown input bit-ticks (treated as low):",
      sum(unknown[c] for c, n in signals.items() if not n.endswith("_clk")), file=sys.stderr)
