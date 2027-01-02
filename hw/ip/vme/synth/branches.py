# SPDX-License-Identifier: SHL-0.51
"""Split large AOI211-driven buffer trees in a Nangate45 VME netlist."""
import copy
from collections import defaultdict


def split_branches(module):
    cells = module["cells"]
    loads = defaultdict(list)
    highest = 0
    for cell in cells.values():
        for pin, bits in cell["connections"].items():
            for index, bit in enumerate(bits):
                if isinstance(bit, int):
                    highest = max(highest, bit)
                    if cell["port_directions"][pin] == "input":
                        loads[bit].append((bits, index, cell["type"]))
    # Generated buffer nets do not necessarily have a netname.
    for table in ("netnames", "ports"):
        for wire in module[table].values():
            for bit in wire["bits"]:
                if isinstance(bit, int):
                    highest = max(highest, bit)

    count = 0
    for cell in list(cells.values()):
        if cell["type"] != "AOI211_X1":
            continue
        sinks = loads[cell["connections"]["ZN"][0]]
        if len(sinks) < 3 or not all(kind.startswith("BUF_") for _, _, kind in sinks):
            continue
        # Keep the original driver for the first pair. Each copy has
        # identical inputs and drives at most two buffer roots.
        for start in range(2, len(sinks), 2):
            highest += 1
            clone = copy.deepcopy(cell)
            clone["connections"]["ZN"] = [highest]
            name = f"vme_branch_{count}"
            if name in cells:
                raise ValueError(f"Duplicate cell {name}")
            cells[name] = clone
            for bits, index, _ in sinks[start:start + 2]:
                bits[index] = highest
            count += 1
    return count
