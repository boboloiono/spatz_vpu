#!/usr/bin/env python3
"""Group failing OpenSTA endpoints from a buffered VME build by destination."""

import re
from collections import defaultdict
from pathlib import Path


def destinations(netlist):
    # Flattened DFF names are numeric. Recover their RTL destination from Q.
    flip_flops = {}
    current = None
    for line in netlist:
        match = re.match(r"\s*DFF\w* (_\d+_) \(", line)
        if match:
            current = match[1]
        elif current:
            output = re.search(r"\.Q\(([^)]+)\)", line)
            if output:
                flip_flops[current] = output[1].strip().lstrip("\\")
                current = None
            elif ");" in line:
                current = None
    return flip_flops


def group(pin, names):
    cell = pin.split("/")[0]
    name = names.get(cell, cell).removeprefix("i_compute_array.")
    name = re.sub(r"\[\d+\]", "", name).removeprefix("gen_row.gen_col.")
    if name == "i_accumulator" and "i_byte_gate" in pin:
        return "i_accumulator.byte_gate"
    return name.strip()


if __name__ == "__main__":
    with Path("buffered.v").open() as netlist:
        names = destinations(netlist)
    failures = defaultdict(list)
    with Path("violations.rpt").open() as report:
        for line in report:
            if "(VIOLATED)" in line:
                fields = line.split()
                failures[group(fields[0], names)].append(float(fields[-2]))
    print("Endpoints  Worst slack (ns)  Destination")
    for name, values in sorted(failures.items(), key=lambda item: min(item[1])):
        print(f"{len(values):9}  {min(values):16.4f}  {name}")
    print(f"Failing endpoints: {sum(map(len, failures.values()))}")
