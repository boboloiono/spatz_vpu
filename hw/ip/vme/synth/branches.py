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


def balance_control(module, top):
    """Restructure only Nangate45 controller and accumulator enable logic."""
    cells = module["cells"]
    loads = defaultdict(list)
    highest = 0
    for cell in cells.values():
        for pin, bits in cell["connections"].items():
            for index, bit in enumerate(bits):
                if isinstance(bit, int):
                    highest = max(highest, bit)
                    if cell["port_directions"][pin] == "input":
                        loads[bit].append((bits, index))
    for table in ("netnames", "ports"):
        for wire in module[table].values():
            for bit in wire["bits"]:
                if isinstance(bit, int):
                    highest = max(highest, bit)

    def gate(prefix, kind, **inputs):
        nonlocal highest
        highest += 1
        name = prefix + str(highest)
        if name in cells:
            raise ValueError(f"Duplicate cell {name}")
        out = "Z" if kind == "BUF_X4" else "ZN"
        cells[name] = dict(
            hide_name=0, type=kind, parameters={}, attributes={},
            port_directions={**dict.fromkeys(inputs, "input"), out: "output"},
            connections={**inputs, out: [highest]})
        return [highest]

    def replace(cell, kind, left, right):
        cell.update(type=kind,
                    port_directions={"A1": "input", "A2": "input", "ZN": "output"},
                    connections={"A1": left, "A2": right, "ZN": cell["connections"]["ZN"]})

    enables = {net["bits"][0] for name, net in module["netnames"].items()
               if name.endswith(".tlsu_write")}
    for cell in list(cells.values()):
        pins = cell["connections"]
        if top and cell["type"] == "OAI33_X1" and len(loads[pins["ZN"][0]]) >= 3:
            # !(OR(A) & OR(B)). Buffer the two terms independently.
            terms = [gate("vme_or_", "OR3_X1", A1=pins[k+"1"], A2=pins[k+"2"],
                          A3=pins[k+"3"]) for k in "AB"]
            replace(cell, "NAND2_X1", *terms)
        if not top and cell["type"] == "AOI221_X1" and pins["A"][0] in enables:
            # The late LSU enable bypasses the two product terms.
            other = gate("acc_other_", "AOI22_X1", A1=pins["B1"], A2=pins["B2"],
                         B1=pins["C1"], B2=pins["C2"])
            inactive = gate("acc_inv_", "INV_X1", A=pins["A"])
            replace(cell, "AND2_X1", other, inactive)

    if top:
        name = "i_controller.i_clean_queue.fifo_i.read_pointer_q"
        if name not in module["netnames"]:
            return
        net = module["netnames"][name]["bits"][0]
        sinks = loads[net]
        for start in range(0, len(sinks), 8):
            branch = gate("vme_control_", "BUF_X4", A=[net])
            for bits, index in sinks[start:start + 8]:
                bits[index] = branch[0]
