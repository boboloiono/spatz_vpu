"""Distribute data and control loads in a hierarchical Yosys JSON netlist."""
import collections
import json
import os
import sys

branch_size = int(os.environ.get("VME_BUFFER_BRANCH", "16"))
if branch_size not in (8, 16):
    raise ValueError("VME_BUFFER_BRANCH must be 8 or 16")
threshold = branch_size * 3 // 2

with open(sys.argv[1]) as src:
    design = json.load(src)

# A hierarchical input can feed many leaf pins. Count those pins after
# buffering each child, before grouping its parent's loads.
weights = {}
leaf_loads = os.environ.get("VME_LEAF_LOADS", "0") == "1"
buffer_reset = os.environ.get("VME_BUFFER_RESET", "0") == "1"
excluded = {"CK", "clk_i", "G", "GN"}
if not buffer_reset:
    excluded.update(("rst_ni", "RN", "SN"))


def distribute(name):
    if name in weights:
        return
    module = design['modules'][name]
    weights[name] = {}
    if not module['cells']:
        return
    loads = collections.defaultdict(list)
    clocks = set()
    weak = set()
    for cell in module['cells'].values():
        kind = cell['type']
        # Reserve drive margin for stacked NOR pull-ups in the reset-buffered flow.
        if buffer_reset and kind in ('NOR3_X1', 'NOR4_X1'):
            weak.update(cell['connections']['ZN'])
        if leaf_loads and kind in design['modules']:
            distribute(kind)
        for pin, bits in cell['connections'].items():
            if cell['port_directions'][pin] != 'input':
                continue
            if pin in excluded:
                clocks.update(bits)
            for index, bit in enumerate(bits):
                if isinstance(bit, int):
                    weight = weights.get(kind, {}).get((pin, index), 1) if leaf_loads else 1
                    loads[bit].append((bits, index, weight))

    next_bit = max(b for wire in module['netnames'].values()
                   for b in wire['bits'] if isinstance(b, int)) + 1
    first = next_bit

    def buffer(sinks):
        nonlocal next_bit
        bit = next_bit
        next_bit += 1
        for bits, index, _ in sinks:
            bits[index] = bit
        source = [None]
        module['cells'][f'vme_buf_{bit}'] = dict(
            hide_name=0, type='BUF_X4', parameters={}, attributes={},
            port_directions={'A': 'input', 'Z': 'output'},
            connections={'A': source, 'Z': [bit]})
        return source, 0, 1

    # Retain the original top-down branch order for area comparisons.
    def uniform(net, sinks):
        if len(sinks) <= branch_size:
            for bits, index, _ in sinks:
                bits[index] = net
            return
        width = branch_size
        while width * branch_size < len(sinks):
            width *= branch_size
        for start in range(0, len(sinks), width):
            source, _, _ = buffer([])
            source[0] = net
            uniform(next_bit - 1, sinks[start:start + width])

    # Group heavy inputs separately, then buffer the branch inputs until
    # the original driver sees at most branch_size buffer pins.
    for net, sinks in loads.items():
        if net in clocks:
            continue
        if not leaf_loads:
            if len(sinks) > threshold:
                uniform(net, sinks)
            continue
        total = sum(item[2] for item in sinks)
        if total > (threshold // 2 if net in weak else threshold):
            while total > (branch_size // 2 if net in weak else branch_size):
                branches = []
                group = []
                size = 0
                for item in sinks:
                    if group and size + item[2] > branch_size:
                        branches.append(buffer(group))
                        group = []
                        size = 0
                    group.append(item)
                    size += item[2]
                branches.append(buffer(group))
                sinks = branches
                total = len(sinks)
            for bits, index, _ in sinks:
                bits[index] = net
        loads[net] = sinks

    for pin, port in module['ports'].items():
        if port['direction'] == 'input':
            for index, bit in enumerate(port['bits']):
                weights[name][pin, index] = max(1, sum(x[2] for x in loads[bit]))
    print(name, next_bit-first)


for name in design['modules']:
    distribute(name)
if os.environ.get("VME_SPLIT_BRANCHES") == "1":
    from branches import split_branches
    print("Replicated control cells:", split_branches(design["modules"]["vme"]))

if os.environ.get("VME_PRIVATE_MAC") == "1" and "vme" in design["modules"]:
    from branches import balance_control
    for name, module in design["modules"].items():
        if name == "vme" or name.endswith("local_accumulator"):
            balance_control(module, name == "vme")

with open(sys.argv[2], 'w') as out:
    json.dump(design, out)
