# Vector Matrix Engine

VME is the matrix execution IP used by Spatz. The initial extracted
configuration targets FP16 operands and FP32 accumulation with a 16 x 16
logical tile, an 8 x 8 compute edge, and four resident FP32 accumulator tiles.

## Spatz integration

Generate the package with `make -C hw config CFG="$PWD/hw/cfg/spatz_cluster.vme.dram.hjson"`.
Select Bender targets `-t spatz -t vme` and defines `-DVME -DDOUBLE_BW -DBUF_FPU`.
Use FPnew `pulp-v0.2.3`. The cluster supplies Snitch instruction offload and
the matching memory configuration. The default configuration uses packed
FP16 pairs. Leave `VME_IMPLICIT_K_ROWS` undefined for the packed benchmarks.
Run `make -C hw config` to regenerate the default package.

### Floating-point formats

The Spatz integration supports standard FP16 inputs for widening SDOTP
and FP32 inputs for FMA. It does not implement alternate input formats.
Following the [Zvt v0.4 configuration rules](https://github.com/riscv/riscv-isa-manual/blob/7a30fdcd48e54f858543c1bf01d8e1d7f87ffc01/src/unpriv/zvt.adoc#L356-L401),
an unsupported `altfmt=1` request through `msetmtype` or `msetmtypei`
sets `vtype.vill`, clears the other `vtype` fields and clears `mtype`.
A supported configuration clears `vill`. The decoder rejects `vtfmm.alt.tvv`.

## Parameter model

VME separates parameters according to what they are allowed to change. Values
that affect commands or packed interfaces are constants in `vme_pkg`; only
implementation choices are module parameters.

| Class | Parameters | Baseline | Where configured |
| --- | --- | ---: | --- |
| Architectural command contract | logical tile count, maximum K steps | 16, 4 | `vme_pkg.sv` |
| Host integration contract | in-flight IDs, VLEN, vector-register count, VRF word width | 8, 512, 32, 256 bits | `vme_pkg.sv` and checked by the host adapter |
| Propagated structure | tile edge, accumulator-word width, compute edge, maximum VRF-group words, MAC pipeline registers, optional FP16/FP32 FMA datapaths | 16, 32, 8, 16, 4, disabled/disabled | adapter and `vme` module parameters |
| Derived | VRF words, accumulator banks/depth, spatial beats, address and mask widths | computed | never overridden independently |

For example, changing `ComputeEdge` changes the number of PEs and causes
spatial-beat count and accumulator depth to be recomputed locally. The wrapper
derives `AccWordBytes` from `AccWordWidth` and passes it to the array and tile LSU.
The package defaults still size packed host-interface types, so a non-default
integration must provide a matching package and adapter configuration.

The physical accumulator word has a fixed elaboration-time width. Its write
enable has one lane per byte, while `msetmtype.tew` dynamically groups those
lanes into one, two, or four-byte elements. For a 32-bit accumulator word the
runtime number of element masks is therefore `AccWordWidth / TEW`: four for
TEW8, two for TEW16, and one for TEW32. The SystemVerilog port remains four
byte enables wide because a signal width cannot change at runtime.

`FullWordMacOnly` defaults to zero. Spatz enables it when FP16 FMA is
disabled because its controller accepts only aligned TEW32 MAC destinations.
Both FP32 FMA and widening FP16 SDOTP then use the whole accumulator word.
Tile loads, stores, moves and clears retain TEW8, TEW16 and TEW32 views.
Hosts that issue narrow MACs must leave this parameter disabled.

The host supplies the vector element width in `request_t.sew`. The mover
generates VRF addresses locally. Both directions share one accumulator slice
and element range, with tile reads taking priority. The controller bounds the requested length by
the selected row or column, the tile edge and `vl` before enqueueing a move.
It clamps `vstart` to the tile edge so a large starting index keeps every
byte disabled. A 16-element slice at TEW32 spans at most two 256-bit VRF
words. Each direction therefore uses one bit for the current word and one
for the last word. The mover computes the last index from the final element
at dispatch. Empty slices complete without requesting VRF read data.

The mover can buffer a VRF response while a tile read is active. Reset
clears the pending flag. The data register loads only on a response and
its contents are meaningful only while pending. The mover writes the
accumulator when the tile read path is idle. Both directions share one
address decoder for the first lane and one byte mask derived from the
slice length and `vstart`. The tile LSU has its own decoder and can access
a different tile concurrently.

For the 16 × 16 tile and 256-bit VRF port, the mover selects adjacent
physical rows for row transfers and groups of four physical columns for
column transfers. The following mapping applies to one VRF word.

| TEW | Elements | Row transfer | Column transfer |
| --- | ---: | --- | --- |
| 8 | 16 | Four packed words from one row | One byte from each of two columns across eight rows |
| 16 | 16 | Four pairs of words from adjacent rows | One halfword from each of four columns across four alternating rows |
| 32 | 8 | Eight consecutive words from one row | One word from each of eight rows in one column |

A full TEW32 slice uses two VRF words. The second word starts at element
eight. Narrow column writes align each lane once before distributing the
data and byte mask to the selected PEs.

`src/vme_pkg.sv` owns the command, completion, VRF, and tile-memory types.
`src/vme.sv` does not import
`spatz_pkg` or `rvv_pkg`. The adapter at
`hw/src/spatz_vme.sv` translates decoded Spatz requests into the
smaller VME command and converts the completion and tile-transfer channels
back to Spatz types. Elaboration-time checks reject mismatched architectural
or integration contracts before simulation.

## Area and storage trends

The first standalone IP used 86,530 bits of RTL state. At the end of the
storage study below, the packed configuration used 82,991 bits (4.09%
less) and implicit K rows used 84,015 bits (2.91% less).

### Electrical repair before placement

For the integrated Nangate45 recipe, export `VME_BUFFER_RESET=1` before
`repair.sh` together with leaf-load accounting, branch splitting and control
sizing. This builds a reset tree, reduces the load on weak NOR outputs and
isolates overloaded control gates with buffers. The input reset drives two
buffer roots in each configuration. Reset remains excluded from data timing.
The flow writes the remaining electrical violations to `electrical.rpt`.

| Four-stage MAC | Area (µm²) | Max fanout | Cap margin (fF) | Setup WNS (ns) | Hold slack (ns) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Shared | 1,369,249 | 24 | 1.43 | −3.3634 | +0.0678 |
| Private | 1,582,434 | 24 | 0.95 | −3.2694 | +0.0678 |

Both configurations meet the pre-placement fanout, capacitance and slew
limits. The following baseline tables use the original unbuffered reset.

### Shared operand register experiment

The four-stage array can share row and column input registers while retaining
private multipliers and result registers. To reproduce the experiment, start
in a fresh build directory with `ip` set to the absolute VME IP directory.
Use the same integrated electrical repair options as above.

```sh
cp -R "$ip/src" experimental
export VME_SRC="$PWD/experimental" VME_PRIVATE_MAC=0 VME_BUFFER_RESET=1
sed -i "s/SharedProduct = EnableFMA32 .*;/SharedProduct = 1'b0;/" experimental/compute_array.sv
export VME_TOP=vme FLOW=timing VME_LEAF_LOADS=1 VME_SPLIT_BRANCHES=1 VME_SIZE_CONTROL=1
bash "$ip/synth/run.sh" "$deps" "$lib"
bash "$ip/synth/repair.sh" "$NANGATE45_LEF"
```

The mixed-format test matched 77,711 active results over 1,803 beats.
After pre-placement repair the array and controller occupy 1,506,234 µm²,
4.82% less than the private configuration. Setup WNS improves by 20.6 ps
to −3.2488 ns, while TNS worsens from −30,795.4 to −32,269.1 ns. The
worst FMA endpoint loses 118.2 ps. The shared multiplier configuration
still has the smallest area. Keep the shared operand variant experimental.

### Placement-aware timing at 0.95 GHz

Use the integrated electrical flow with `VME_PLACE=1` and
`VME_ENDPOINT_REPORT=1` before running `repair.sh`. OpenROAD places the
pins on metal3 and metal4, spreads cells at target density 0.76 and
repairs signal nets using placement RC before detailed placement. Run
`python3 "$ip/synth/setup_groups.py"` in the build directory to classify
the failing endpoints. The following results use the first legal placement
(`placed.odb`) for both configurations.

| Metric | Shared | Private |
| --- | ---: | ---: |
| Cell area (µm²) | 1,462,973 | 1,675,294 |
| Setup WNS (ns) | −3.4986 | −3.4498 |
| Setup TNS (ns) | −39,475.8750 | −35,811.8594 |
| Hold slack (ns) | +0.0688 | +0.0689 |
| Failing setup endpoints | 32,039 | 35,413 |
| Accumulator byte gate slack (ns) | −0.4155 | −0.5834 |
| VRF write data slack (ns) | −0.3814 | −0.4968 |
| Tile LSU data slack (ns) | −0.2624 | −0.2433 |
| Capacitance violations | 53 | 0 |

Both placements pass the fanout and slew checks. The shared placement
exceeds the worst load limit by 2.17 fF. To isolate residual control
outputs and legalize again, run the following in the shared build.

```sh
export VME_SYNTH_DIR="$ip/synth"
openroad -threads 1 -no_init -exit "$VME_SYNTH_DIR/refine.tcl"
```

The second legalization adds 53 buffers and leaves `refined.rpt` empty.
The shared design occupies 1,463,071 µm². Setup WNS and hold slack are
unchanged and TNS is −39,478.9375 ns. Both designs still fail setup,
including accumulator control and readout paths outside the arithmetic
units. The estimates use ideal clocks and placement RC. Clock-tree
synthesis and routing are still required for signoff.

### Projection activity and energy model

The workload projects eight batches of 16 points onto 16 directions with
two FP16 products per output. Each implementation completed 4,096 MACs
in 882 cycles with zero incorrect outputs. The projection uses column
stores. It spends only 32 cycles accepting compute beats.

| RTL clock | Shared rising edges | Private rising edges |
| --- | ---: | ---: |
| Operand capture | 32 | 32 |
| FPU | 64 | 64 |
| FP32 FMA | 0 | 0 |
| FP16 SDOTP | 40 | 48 |
| Shared result | 32 | 0 |

The following estimates use the same first legal placements as the timing table.

| MAC | Internal (mW) | Switching (mW) | Leakage (mW) | Total (mW) | pJ/MAC |
| --- | ---: | ---: | ---: | ---: | ---: |
| Shared | 316.51 | 254.09 | 35.59 | 606.19 | 137.40 |
| Private | 154.55 | 112.42 | 40.32 | 307.29 | 69.65 |

The private configuration uses 49.3% less estimated energy per MAC in this
projection. Combinational cells account for most of the difference.

Power uses Nangate45 typical cells with an ideal 0.95 GHz clock. The
estimate includes leakage. Energy per MAC is total power in watts times
882 cycles divided by 950 MHz and 4,096 MACs. The clock rate is a modeling
assumption. Neither build closes setup at that frequency.

Capture only the VME ports and compute clocks with Questa. In this example
`$vme` names the VME core instance. Select the same workload window in both
traces and use the trace timescale for the start tick and period.

```tcl
vcd file activity.vcd
vcd add -ports $vme/*
vcd add $vme/i_compute_array/*clk*
```

From each placed build directory run the following commands.

```sh
python3 "$ip/synth/activity.py" activity.vcd --start 16500000 --period 1000 --cycles 882 > activity.tcl
openroad -threads 1 -no_init -exit "$ip/synth/power.tcl"
```

The projection trace uses 1 ps ticks. The window encloses the VME requests
and has the same duration as the software counter. All 1,427 non-clock
input bits receive activity and duty constraints. Unknown values are
modeled as zero. The trace contains 668,192,000 unknown input bit-ticks
including inactive data buses. The model sets MAC clock-enable duty from
observed clock pulses and propagates internal activity statistically.
Enable transitions and clock-tree power are excluded. Use timed gate-level
activity and routed parasitics to validate the energy ranking.

### Optional private MAC timing configuration

Define `VME_PRIVATE_MAC` for RTL elaboration to use the existing input,
product and output stages of each arithmetic unit. This keeps the four
pipeline stages and accepts one spatial beat per cycle. The shared
configuration remains the default. The private configuration increases
mapped area by 15.2% and removes the combinational shared product and
result selection from the arithmetic register boundaries.

For a separate build, export `VME_PRIVATE_MAC=1` before running **both**
commands in the integrated timing recipe above. The Nangate45 mapping
also buffers the clean queue selector, decomposes loaded OAI33 gates in
the controller and factors the late LSU enable out of the accumulator
clock gate logic. No arithmetic paths are excluded from STA.

| Private MAC at 0.95 GHz | Slack (ns) |
| --- | ---: |
| Scoreboard waiting bits | +0.0323 |
| Tile LSU data | +0.0699 |
| VRF write data | +0.0028 |
| Accumulator byte clock enables | +0.0145 |
| External registers to arithmetic registers | +0.8553 |
| Arithmetic registers to external registers | +0.8110 |
| FP32 FMA internal | −2.0230 |
| Widening SDOTP internal | −3.2694 |
| Worst hold | +0.0678 |

The private build occupies 1,577,594 µm². All 19,520 negative setup
endpoints are inside FMA (8,192) or SDOTP (11,328). Overall WNS remains
−3.2694 ns and TNS is −30,795.4004 ns. The reset fanout of 35,809
exceeds 24, and the worst capacitance exceeds its limit by 29.92 fF.
These are pre-placement estimates with an ideal clock.

The mixed-format simulation checked 77,711 active PE results over
1,803 valid beats. The nine cluster regressions passed. TQ64 T256
FlashAttention took 70,457 cycles and point projection took 882 cycles.

### Integrated setup and hold at 0.95 GHz

The full VME build at `0aa77f2` uses the original FMA and SDOTP sources
from `4958719`, four MAC stages, TE16, CE8 and 32-bit accumulator words.
Run in an empty directory with sv2v, Yosys 0.35, OpenSTA and OpenROAD.
Use absolute paths to the IP, Bender dependencies, Nangate45 typical
Liberty file and the directory containing the technology and cell LEFs.

```sh
VME_TOP=vme FLOW=timing "$VME_IP/synth/run.sh" "$CHECKOUTS" "$NANGATE45_LIB"
VME_LEAF_LOADS=1 VME_SPLIT_BRANCHES=1 VME_SIZE_CONTROL=1 \
  VME_ENDPOINT_REPORT=1 VME_ARITH_REPORT=1 \
  "$VME_IP/synth/repair.sh" "$NANGATE45_LEF"
python3 "$VME_IP/synth/setup_groups.py"
```

The timing recipe counts child input loads when building buffer trees.
Five copies of top-level AOI211 gates split large groups of buffer roots.
Two OR gates are resized on the accumulator clock-enable path. The flow
keeps all arithmetic paths timed. The pre-placement model uses a 1.05263 ns
ideal clock, 0.1 ns I/O delays and 5 fF output loads.

| Integrated VME | Before branch splitting and control sizing | After |
| --- | ---: | ---: |
| Area (µm²) | 1,368,899 | 1,368,913 |
| VRF write data setup (ns) | −0.0297 | +0.0137 |
| Accumulator clock gate setup (ns) | −0.0088 | +0.0022 |
| Non-arithmetic failing endpoints | 235 | 0 |
| Full setup WNS (ns) | −3.3634 | −3.3634 |
| Full setup TNS (ns) | −27,512.4141 | −27,510.7188 |
| Worst hold slack (ns) | +0.0678 | +0.0678 |

The worst Tile LSU data setup slack is +0.0046 ns. The remaining 16,256
failing endpoints comprise 6,144 FMA registers, 8,064 SDOTP registers and
2,048 shared result registers. Endpoint names alone do not determine
whether a path stays inside a module. The worst path starts at SDOTP
`mid_pipe_final_sign_q`, reaches the last SDOTP gate at 4.3192 ns and
crosses a 0.0563 ns selection mux to the PE's shared `word_result`
register. The required arrival time is 1.0121 ns.

The complete engine misses setup at 0.95 GHz. Reset fanout and one
maximum capacitance violation also remain. These estimates exclude clock
skew and routed parasitics. The low-phase latches borrow time.

| Path in the integrated netlist | Worst setup slack (ns) |
| --- | ---: |
| FMA register to FMA register | −1.7891 |
| SDOTP register to SDOTP register | −2.3549 |
| Format tag through the shared product to FMA | −2.2842 |
| Format tag through the shared product to SDOTP | −2.4673 |
| SDOTP to the shared result register | −3.3634 |

### Full VME mapped estimates

The packed configuration uses 16×16 tiles, an 8×8 compute array, four
pipeline stages, FP32 FMA and widening FP16 SDOTP. FP16 FMA is disabled.
The comparison includes the entire `vme` hierarchy and excludes the
Spatz wrapper, VRF and L1.

| Metric | `a4fc719d1f25` | Shared products and row isolation | Reduction |
| --- | ---: | ---: | ---: |
| Mapped cell area (µm²) | 1,490,475 | 1,317,256 | 11.62% |
| Clock power (mW) | 22.56 | 3.11 | 86.22% |
| Sequential power (mW) | 30.13 | 27.96 | 7.19% |
| Combinational power (mW) | 52.08 | 43.68 | 16.12% |
| Total estimated power (mW) | 104.78 | 74.77 | 28.64% |

Yosys 0.35 mapped the design hierarchically to Nangate45 typical cells
with an ABC delay target of 1,053 ps. Each clock gate is counted as one
`CLKGATETST_X1` in both area and power. OpenSTA 2.4 used a 1.05263 ns
clock and per-bit activity and duty cycles from the VME inputs during
the 472-cycle request-to-response window of the M16×N16×K64 widening
MatMul. Both versions took 536 benchmark cycles. The input traces gave
identical activity annotations.

Power depends strongly on activity propagation. A sensitivity check
that also annotated selected internal register outputs reversed the
trend (173 mW to 867 mW). Neither estimate models all internal switching.
Use gate-level activity and a buffered, routed design before drawing
conclusions about silicon power. The unbuffered timing model has negative
slack in both builds and does not establish operation at 0.95 GHz.

### RTL state by revision

Verilator 5.020 elaboration used a 16×16 tile, an 8×8 compute array,
32-bit accumulator words, 256-bit VRF ports, eight in-flight IDs and four
pipeline stages. FP32 FMA and FP16 SDOTP were enabled, with FP16 FMA
disabled. Counts include the bits targeted by clocked nonblocking
assignments across all instances, before synthesis pruning. They exclude
the clock-gating latch. Every row includes 44,544 FPU pipeline bits and
32,768 accumulator data bits.

| RTL revision | Configuration or milestone | Total bits | Other state (bits) | Change from first IP |
| --- | --- | ---: | ---: | ---: |
| `d9418f608d92` | First standalone IP | 86,530 | 9,218 | Baseline |
| `87a011cb978d` | Dedicated tile LSU and cross-TEW tile punning | 88,024 | 10,712 | +1.73% |
| `65a52b53251c` | Distributed tile access and separate dispatch | 83,626 | 6,314 | -3.36% |
| `0a907038f816` | Implicit K rows before full-row buffering | 83,267 | 5,955 | -3.77% |
| `9439bf5332dc` | Implicit K rows with operand reuse | 84,035 | 6,723 | -2.88% |
| `e3403b8a540f` | Implicit K rows with K0 prefetch | 84,035 | 6,723 | -2.88% |
| `e3403b8a540f` | Packed SDOTP | 83,011 | 5,699 | -4.07% |
| `025289dccadd` | Shared slice length, implicit K rows | 84,015 | 6,703 | -2.91% |
| `025289dccadd` | Shared slice length, packed SDOTP | 82,991 | 5,679 | -4.09% |

The controller clips the selected row or column length once. This saves
10 bits in the two-entry LSU queue and 10 bits in the active request.
The 512-bit payload is initialized on request acceptance and needs no reset.

For a comparison that includes the dedicated tile LSU and tile punning
on both sides, use `87a011cb978d` as the baseline. Packed SDOTP saves
5,033 bits (5.72%) and implicit K rows save 4,009 bits (4.55%). The
accumulator zero flags alone fell from 4,096 to 1,024 bits, and pipeline
tags fell from 316 to 124 bits. The implicit operand buffer grew from
256 to 1,024 bits. K0 prefetch reuses that buffer.

### Generic synthesis

Yosys 0.35 with ABC produced the following generic cell counts. The tile
LSU was synthesized separately with eight memory ports and flattened
hierarchy. The full packed VME used hierarchical synthesis with FP32 FMA
enabled. The two scopes overlap and must not be added together.

| Scope | `87a011cb978d` | `e3403b8a540f` | Cell count reduction |
| --- | ---: | ---: | ---: |
| Tile LSU only | 313,689 | 21,097 | 93.27% |
| Full packed VME | Unavailable | 1,552,807 | Unavailable |

The full packed VME comparison uses a 16×16 tile, 8×8 PEs, four
pipeline stages, eight memory ports, FP32 FMA and FP16 SDOTP. Both
the reference and optimized builds use the same hierarchical flow
with FP16 FMA disabled.

| Full VME | Generic cells | Reduction from `e3403b8a540f` |
| --- | ---: | ---: |
| `e3403b8a540f` | 1,552,807 | — |
| `98daf8995406` | 1,464,029 | 5.72% |
| `39e709f6e2ec` | 1,420,989 | 8.49% |
| Optimized OPE datapaths | 1,273,213 | 18.01% |

The OPE changes save 147,776 generic cells (10.40%) relative to
`39e709f6e2ec`. The mapped flip-flop count drops from 81,135 to 80,175.
Each of the 64 PEs saves six SDOTP bits and nine FP32 FMA bits.
Both builds contain one clock-gating latch. Generic cell counts do
not measure physical area, clock frequency or energy.

#### Full VME cell breakdown

Each generic cell is counted once. The arithmetic and accumulator
rows include all 64 instances and their submodules. The remaining
compute-array logic includes routing, address decoding and feedback.

| Block | `39e709f6e2ec` | Optimized OPE datapaths | Share after optimization |
| --- | ---: | ---: | ---: |
| FP16 SDOTP | 599,616 | 460,224 | 36.15% |
| FP32 FMA | 459,776 | 451,392 | 35.45% |
| Accumulator tiles | 243,456 | 243,456 | 19.12% |
| Remaining compute array | 86,874 | 86,873 | 6.82% |
| Tile LSU | 21,343 | 21,343 | 1.68% |
| Controller, queues and scoreboard | 6,127 | 6,128 | 0.48% |
| MAC scheduler | 3,314 | 3,314 | 0.26% |
| Mover control and buffer | 390 | 390 | 0.03% |
| VME wrapper | 93 | 93 | 0.01% |
| **Total** | **1,420,989** | **1,273,213** | **100%** |

#### Isolated block measurements

For FP16 products accumulated in FP32, SDOTP normalization uses one
shifted sum for the mantissa and sticky reduction. The exponent is
adjusted in parallel. Yosys SAT proved all normalization outputs
equivalent for every binary input combination in this configuration.

| Synthesis scope | Before | After | Generic cell reduction |
| --- | ---: | ---: | ---: |
| Standalone normalization | 771 | 644 | 16.47% |
| One hierarchical SDOTP with three distributed pipeline registers | 9,291 | 9,080 | 2.27% |

The standalone normalization path fell from 29 to 25 generic logic
levels. Both SDOTP builds contain 416 flip-flops. These measurements
use separate synthesis tops and are outside the full VME comparison
at `39e709f6e2ec`.

The first SDOTP addition orders the two products once and inserts
the accumulator according to its exponent. Byte-grouped prefix ORs
provide the sticky bits for both alignment shifts. Yosys SAT verified
all outputs for each of the six reachable exponent orderings with
all other inputs unrestricted. Comparison codes `010` and `101` violate
transitivity and had unspecified outputs in the reference RTL.

| Synthesis scope | Before | After | Generic cell reduction |
| --- | ---: | ---: | ---: |
| Standalone first shift and add | 2,102 | 1,486 | 29.31% |
| One SDOTP with the normalization change above | 9,080 | 8,470 | 6.72% |

The standalone first shift and add path fell from 55 to 42 generic
logic levels. The SDOTP retains 416 flip-flops and the same three
pipeline stages.

Exponent preparation shares the product bias correction and uses the
same comparisons for exponent ordering, sign selection, zero detection
and subtraction control. Equal exponents preserve X, Y, Z order. The
format bias table uses constants derived from FPnew at elaboration.
Yosys SAT verified all outputs for unrestricted binary inputs in the
FP16-to-FP32 configuration.

| Synthesis scope | Before | After | Generic cell reduction |
| --- | ---: | ---: | ---: |
| Standalone exponent preparation | 1,128 | 626 | 44.50% |
| One SDOTP with both changes above | 8,470 | 7,958 | 6.04% |

The exponent preparation path fell from 61 to 40 generic logic levels.
The VME wrapper fixes the operation to SDOTP and disables sign inversion.
The specialized datapath omits the vector-sum selections and uses a
constant overflow threshold per enabled destination format. The second
adder reuses the minimum sign selected during exponent preparation.
This removes six pipeline bits without changing the register enables.

FMA aligns only the retained mantissa bits and computes the sticky bit
from a prefix OR. The middle stage carries a one-bit normalization
decision instead of the exponent difference. Both normalization
directions share the reduction of the low bits.

| Standalone unit, three distributed registers | Before | After | Reduction | Flip-flops |
| --- | ---: | ---: | ---: | ---: |
| FP16 → FP32 SDOTP after exponent preparation | 7,958 | 7,136 | 10.33% | 416 → 410 |
| FP32 FMA | 7,222 | 6,954 | 3.71% | 251 → 242 |
| FP16 FMA (optional) | 2,592 | 2,484 | 4.17% | 138 → 132 |

Across all SDOTP changes, the standalone count fell from 9,291 to
7,136 cells (23.19%). The standalone counts use separate synthesis
tops. Use the full hierarchy above for the integrated cost.

Yosys proved sequential equivalence for all six FMA formats with three
distributed pipeline registers. For the SDOTP wrapper, SAT compared all
eight supported format configurations both without registers and with
three distributed registers. The pipelined check covered five cycles
starting from reset with unrestricted register enables.
A 20,000-cycle Questa comparison exercised FP16 and FP32 FMA and FP16 →
FP32 SDOTP with randomized operands, special values, resets and stalls.

For one PE with 16 accumulator words, two transfer ports and 32-bit
words, selecting the data and zero flag in parallel reduced the standalone
`local_accumulator` count from 4,704 to 3,805 generic cells (19.11%).
The longest combinational path in the generic netlist fell from 18 to 6
logic levels. Both versions use 512 data bits and 16 zero flags.

For a 16×16 tile on an 8×8 PE array, each physical column shares a
write-data and byte-mask selector across its rows. TEW16 routes two
distinct words to a row pair. TEW8 and TEW32 enable one row. The
isolated `tile_word_routes` block in `compute_array.sv` dropped from
53,142 to 22,848 generic cells (57.01%) with the longest path unchanged
at 14 logic levels. Yosys SAT proved equivalent read data, write data
and byte enables for all binary inputs. This block sits outside the
standalone tile LSU.

With the same 16×16 tile and 8×8 PE array, `mover_routes` shares
row-move source selection across each physical column. Column moves
reuse the same four-column pattern across groups. Only the selected
group receives the data and byte enables. Isolated synthesis of the
combined read and write routes reduced the count from 78,732 to 52,983
generic cells (32.70%). The longest path stayed at 14 logic levels.
This measurement excludes lane alignment and the accumulator banks.

The mover and tile LSU can read different accumulator addresses in the
same cycle. Each read path independently selects a pair of adjacent
rows per column, then selects the column within each four-column group
for narrow elements. Column moves select the group directly. These
selectors add no pipeline registers or arbitration.

| Isolated routing block | Before read selection change | After | Cell reduction | Logic levels |
| --- | ---: | ---: | ---: | ---: |
| `tile_word_routes` | 22,848 | 17,729 | 22.40% | 14 → 9 |
| `mover_routes` | 52,983 | 43,792 | 17.35% | 14 → 10 |

Yosys SAT proved both blocks equivalent to their respective versions
before the read change for all binary inputs at the 16×16 tile and
8×8 PE configuration. Each row covers both read and write routing.

The separate `tile_pack` and `tile_unpack` logic in `compute_array.sv`
formats column writes once per 32-bit word and uses a balanced OR
reduction for column reads. Row reads apply the byte enables and read
qualifier together. With a 512-bit tile interface, isolated synthesis
of these two blocks together dropped from 7,413 to 3,319 generic cells
(55.23%) and from 30 to 18 logic levels. Yosys SAT verified the read
data, write data and write mask for all binary inputs, including
arbitrary lane selections.

For one row of eight SDOTP PEs, the accumulator read path selects the
halfword in parallel with element-width decoding, then masks the data
before the final byte shift. Forwarding bypasses both shifts. The
pipeline tag retains the write mask in physical byte positions.
Isolated synthesis of the feedback logic and tag mask generation
reduced the count from 1,902 to 1,811 generic cells (4.78%) and the
longest path from 17 to 7 logic levels. This scope excludes arithmetic
units, accumulator storage and pipeline registers. Yosys SAT verified
the addends, write data, byte enables and tag mask for all binary inputs.

Generic cells have different physical sizes. A physical area comparison
requires mapping both revisions to the same standard-cell library with
the same timing constraints.

## Integration boundary

The host processor owns ISA decode, vector-register dependencies, and
architectural retirement. VME owns matrix execution, resident tile state,
unit issue, and local resource hazards. `compute_array.sv` is a distributed PE
array: every PE contains its FPU/SDOTP datapath and local accumulator, keeping
the feedback path local as `accumulator -> FPU addend -> FPU result ->
accumulator`. There is no centralized tile-register-file wrapper or
accumulator broadcast back into the compute array.

`mover.sv` owns tile-to-vector and vector-to-tile request lifetime,
word sequencing, VRF response buffering, and retirement. `tile_lsu.sv`
aligns each tile slice once and distributes fixed-width words across the
memory ports. An unaligned 64-byte row spans nine 64-bit words. With eight
ports, port zero issues the ninth word after all first-group responses
arrive. Each port tracks acceptance and completion independently. A zero-length
slice completes without accessing memory or the accumulator. TCDM,
AXI, cache, and virtual-memory protocols remain in the host-side adapter.

`compute_array.sv` steers bank accesses. Each PE keeps one zero flag per
32-bit word in `local_accumulator.sv`. In the default configuration each PE
holds 16 words. The mover and tile LSU each select one of eight aligned
word pairs using a one-hot group select. Port 0 accesses the even word
and port 1 the odd word. The FPU retains separate read and write addresses.
The controller grants at most one writer per physical word. A simulation
assertion checks this invariant for the MAC, mover and tile LSU. The three
clients can write different words concurrently. Low-phase input latches
hold the write payloads and selects while the gated high-phase byte
latches update. Storage uses inverted data internally. Reads restore the
original polarity. A first partial write after clear relies on zero-filled
inactive bytes and updates the entire word.

### Tile LSU column stores

VTSE gathers a column through the existing accumulator LSU ports. Each
PE row selects a group of four physical columns. The byte and halfword
permutations match the mover, with independent read data and control.
A direction bit distinguishes column zero from a row starting at zero.
The LSU predecodes the bank at dispatch. A TEW32 column longer than eight
elements advances to the upper bank only after the first read handshake.
The memory strobes protect bytes outside the requested prefix.

| Full 16-element column | Accumulator read beats | VTSE latency (cycles) | Serial baseline (cycles) |
| --- | ---: | ---: | ---: |
| TEW8 | 1 | 5 | 20 |
| TEW16 | 1 | 5 | 20 |
| TEW32 | 2 | 6 | 20 |

Latency runs from command acceptance to response in the standalone VME
test with aligned column zero, eight always-ready ports and one-cycle
memory responses. Gather and memory issue are sequential. Empty slices
skip gather. Row prefixes still use one beat. VTLE writes a column one
element at a time.

The mover crosses the compute-array boundary with request metadata and one VRF word.
Mover and tile-LSU writes decode directly into bank-local enables, so partial
updates do not read and rewrite an entire accumulator slice. The expanded
per-PE accumulator buses therefore do not pass through `vme.sv`.

Compute, move, tile memory, and control operations enter independent `stream_fifo`
instances. `tile_scoreboard.sv` records logical-tile
readers and writers at dispatch and tracks RAW, WAR and WAW dependencies
by host instruction ID. Consecutive MACs use queue order and accumulator
forwarding. Other consumers wait for the final MAC writeback. Independent tiles can therefore issue to different
units in the same cycle. In the current Spatz integration, `matrix_enable_i[id]`
is a second tile-ordering check issued by the host matrix table. The host
checks vector-register dependencies separately at the shared VRF ports.

### Shared ports

Spatz arbitrates the two MAC reads as one pair against the VFU. It qualifies
`vrf_rvalid_i[1:0]` with the winner, so the scheduler consumes the pair only
when both data words are valid. The mover uses the third read port separately.
`vrf_rgnt_i[2]` acknowledges capture of the request. The mover waits for
`vrf_rvalid_i[2]` before consuming data, even when the grant has dropped.
The tile-to-vector path advances on the shared write port's acknowledgment.

The tile LSU drives memory requests through the VME boundary. In the
double-bandwidth configuration, Spatz arbitrates each memory port independently
between the VLSU and tile LSU. Each port gives the other client priority after
an accepted request and holds its selection under backpressure. A per-port
FIFO tracks the owner of each accepted request until its in-order response
returns. Both clients can issue concurrently on different ports.
`tile_mem_finished_o` and `tile_mem_store_finished_o` feed host memory
completion accounting.

For a future Ara integration, keep host-specific decode, VRF protocol
conversion, and memory-system protocol conversion in an Ara adapter. The VME
side should use decoded commands, tagged completions, VME-owned VRF channels,
and a generic tile-memory request/response interface. It must not contain a
second architectural decoder or architectural vector-register scoreboard.

## RTL structure

The host drives decoded commands into `vme.sv`. The wrapper connects the
execution units and exposes the VRF and memory ports. `vme_controller.sv`
dispatches each accepted command into one FIFO. An entry advances only
when its host enable, tile dependencies and destination unit permit issue.

| Queue | Depth | Bits per command | Payload bits |
| --- | ---: | ---: | ---: |
| MAC | 4 | 36 | 144 |
| Move | 4 | 31 | 124 |
| Zero or discard | 2 | 11 | 22 |
| Tile memory | 2 | 58 | 116 |

The scoreboard holds an 8-bit wait mask for each of the eight host IDs.
The host must keep each ID unique while its command is queued. The
controller checks this contract in simulation. Dispatch replaces the
consumer's mask and excludes its own ID. All six completion ports clear
producer bits in parallel, including in a mask written on the same edge.
A stalled consumer stays ready when a completed producer's ID is reused.
Only registered masks drive issue readiness.

For TEW8, TEW16 and TEW32, two tile ranges overlap when their IDs match
after ignoring the low bits discarded by either view. MAC ownership is
tracked in four groups of four TEW8 slices. The clear port expands its
selected group to a 16-bit mask for the accumulator banks.

The MAC scheduler fetches operands on VRF ports 0 and 1 and selects the
active lanes. Stalls hold the registered read addresses. The scheduler
computes offsets only for the next beat of the current command. In parallel
it selects the base addresses of the next command for a bubble-free handoff.
One MAC read enable requests both ports. Port 0 reads VS2 (rows) and
port 1 reads VS1 (columns). Both responses must be valid in the same cycle.
The mover reads on port 2 for vector-to-tile (`v2t_`) and writes on port 3
for tile-to-vector (`t2v_`). The tile LSU transfers a row or column slice.
Column stores gather up to eight words per beat. The compute array owns accumulator
addressing and forwarding. The controller checks overlaps in TEW8 slices
until the final writeback, including after a host instruction ID is released.
An empty MAC can complete in the same cycle as an older MAC writes back.

A spatial beat updates one `ComputeEdge` by `ComputeEdge` region.
`BeatsPerEdge = TileEdge / ComputeEdge` and `BeatsPerTile = BeatsPerEdge²`.
For a nonempty tile, each reduction step visits
`ceil(tm / ComputeEdge) × ceil(tn / ComputeEdge)` regions. A full 16×16 tile
on an 8×8 array takes four spatial beats per step. The four-stage arithmetic
latency is configured independently. A partial tile may revisit an accumulator
before its result is available, so the scheduler checks each beat.

For a full tile, beats 0 through 3 start at (row, column) coordinates
(0, 0), (0, 8), (8, 0), and (8, 8). Each source address adds a shared
K offset and its own spatial offset to its base. With 256-bit VRF words,
eight 32-bit lanes occupy one word. Eight 16-bit lanes occupy half a word,
so advancing eight lanes can change the lane selection without changing the
word address.

### FP16 operand layout

Use implicit K rows for general-purpose integrations. Define
`VME_IMPLICIT_K_ROWS` for both the Spatz controller and the VME scheduler
and run software that supplies separate FP16 rows. The packed SDOTP option
places two K values in each 32-bit lane. Existing packed benchmarks use
the default build with the define omitted. Layout selection is fixed at
build time.

With `VME_IMPLICIT_K_ROWS`, the scheduler reads
FP16 groups four vector registers apart. When a full edge fits in a VRF
word, each port buffers the K rows once per instruction. The last response
feeds beat zero directly. Remaining beats use the saved words.
For TK=1 only K0 is read. For TK=2 a full tile takes five
unstalled cycles including the initial K0 read and four SDOTP issues.

On the last buffered beat, the scheduler can request K0 for the next
queued FP16 widening instruction with TK=2. The VRF uses the next ID
while the compute array and completion logic retain the current ID.
Only a complete pair on the retiring edge replaces K0. Otherwise, the
next instruction retries its normal K0 read. With a successful prefetch
and no stalls, consecutive full tiles start four cycles apart.

Both layouts feed the same SDOTP datapath. The host scoreboard, MAC
scheduler, and software must agree on the layout.

For `vtfmm.tvv mt0, v0, v16` with TM=TN=16 and TK=2, VS2 starts at v0
and VS1 at v16. Each 512-bit register spans two 256-bit VRF words.
The table lists (VS2, VS1) word addresses in request order within each beat.

| Tile beat | Packed pair | Implicit K0 | Implicit K1 | FP16 lanes within each implicit word (VS2, VS1) |
| --- | --- | --- | --- | --- |
| 0 | (0, 32) | (0, 32) | (8, 40) | low, low |
| 1 | (0, 33) | buffered | buffered | low, high |
| 2 | (1, 32) | buffered | buffered | high, low |
| 3 | (1, 33) | buffered | buffered | high, high |

### Shared VRF read ports in implicit mode

The Spatz cluster runs the same unpacked ELF for each revision, between
the first two retired `mcycle` reads. Counts are in cycles. The two
denial columns count simultaneous requests on ports 0/1 where the named
client lost arbitration. A denial can coincide with another stall.
Issue overlap counts `i_vfu.word_issued` and an accepted SDOTP beat in the
same cycle. Busy overlap counts VFU FPU or IPU busy together with an occupied
VME compute pipeline. All matrix beats in these windows were SDOTP.

| Kernel | Revision | Cycles | VFU denied | VME denied | Issue overlap | Busy overlap |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| FlashAttention Tq16 T64 D64 Dv64 | 0a907038f816 | 7,290 | 4 | 3 | 0 | 4 |
| FlashAttention Tq16 T64 D64 Dv64 | 9439bf5332dc | 6,902 | 0 | 0 | 0 | 0 |
| FlashAttention Tq16 T64 D64 Dv64 | e3403b8a540f | 6,902 | 0 | 0 | 0 | 0 |
| GEMM-ReLU M192 N64 K128 | 0a907038f816 | 73,446 | 0 | 0 | 0 | 0 |
| GEMM-ReLU M192 N64 K128 | 9439bf5332dc | 64,521 | 0 | 0 | 0 | 0 |
| GEMM-ReLU M192 N64 K128 | e3403b8a540f | 64,521 | 0 | 0 | 0 | 0 |

K-row buffering reduced kernel cycles in both workloads. K0 prefetch
gave no further cycle reduction. Neither unpacked schedule showed
increased overlap between VFU and SDOTP.

## Compute pipeline tags

The arithmetic result produced by an FMA or SDOTP lane does not retain the
identity of the command that generated it. `compute_array.sv` therefore shifts
one shared `pipe_tag` alongside the complete PE array. This is a metadata
pipeline, not an additional arithmetic-data pipeline and not one copy per PE.

The baseline four-stage compute pipeline consists of one shared
operand/addend stage followed by three arithmetic stages. The first
arithmetic stage registers X once per row and W once per column for each
format. Each PE retains its local addend. The tag has the same total depth:

```text
arithmetic: operand register -> FPU stage 1 -> FPU stage 2 -> FPU stage 3 -> result
metadata:   tag stage 0     -> tag stage 1 -> tag stage 2 -> tag stage 3
```

With four stages and FP32 FMA enabled, each PE shares two 12-bit
multipliers between FP32 FMA and the two FP16 products of SDOTP.
The FP32 cross products use operands held by the FP32 clock. A registered
enable per row isolates the FP32 product adder from the shared multipliers
on SDOTP beats and inactive rows. The FP16 products remain available to
SDOTP. Tag stage 2 selects the FP32 FMA or SDOTP result before the shared
writeback register. FP16 FMA retains a separate output register.

The final tag qualifies forwarding and accumulator writes with the row
and column masks. Configurations without shared products select the
arithmetic result at this stage.

The operand and addend registers capture only valid input beats. During
bubbles the tags continue to advance until the last result retires. In a
mixed-format array, each arithmetic clock runs only while a matching tag
is upstream of the final stage. Reset clears the tags, so the operand and
addend registers need no reset.

The array sets `GatedPipeline` only for the shared FP32 FMA and SDOTP
paths. Their register enables are tied high and their clocks stop when
idle. Leave this parameter disabled for a standalone unit that needs
`reg_enable_i` to hold data. Widening SDOTP carries the sign and quiet
bit of a special FP32 result through the middle stage. The exponent is
all ones and the remaining fraction bits are zero for both infinity and
canonical quiet NaN.

Each tag carries the following state for one spatial beat:

| Field | Purpose |
| --- | --- |
| `valid` | Marks an occupied compute-pipeline stage. |
| `completion` | Marks the final beat of the matrix instruction. |
| `id` | Identifies the instruction completed by the result. |
| `tile` | Selects the destination logical accumulator tile. |
| `beat` | Selects the destination spatial beat within that tile. |
| `mask` | Carries the byte lanes selected by the command's runtime TEW. |
| `row_active`, `col_active` | Select the active rows and columns of the current spatial beat. |

At the final stage, `tile` and `beat` select the local-accumulator write
address. PE (r, c) writes only when both `row_active[r]` and `col_active[c]`
are set. A matching
result tag also enables direct accumulator forwarding to the next MAC on the
same tile beat. All valid tags are reduced into `pipe_tile_busy_o`, which
prevents the mover, tile LSU, and incompatible compute accesses from touching
an in-flight tile beat. The scoreboard is notified with `id` only when a tag
marked `completion` reaches the result stage.

Keeping this identity in an explicit shared pipeline allows bubbles,
back-to-back operations on different tiles, partial shapes, and result
forwarding without deriving destination state from a timing counter.

## Zvt v0.4 tile-punning verification

The supported architectural views are TEW8, TEW16, and TEW32.  Their fixed
byte layout follows the Zvt v0.4 `punning()` algorithm.  TEW64 is outside the
current ELEN=32 implementation.  Arithmetic currently accumulates only into
the TEW32 view; narrower views remain available to tile load/store, move, and
zero instructions.

The controller uses a 16-bit mask for both dependency checks and `VTZERO`.
Each bit selects a 256-byte raw tile. For a 16 × 16 tile, the active TEW
determines how many aligned raw tiles one instruction clears.

| TEW | Independent tiles | Example | Raw tiles cleared | Words cleared |
| --- | ---: | --- | --- | ---: |
| 8 | 16 | `vtzero mt5` | 5 | 64 |
| 16 | 8 | `vtzero mt6` | 6–7 | 128 |
| 32 | 4 | `vtzero mt8` | 8–11 | 256 |

The raw tile index depends on the bank and physical row and column.
All four bytes of a word share that index. A cleared word reads as zero.
On its first partial write, the compute array supplies zeros for disabled
bytes and the PE writes the whole word. Later writes use byte enables.
`VTDISCARD` invalidates the entire tile context. Use `VTZERO` to initialize
selected tiles while preserving the rest of the context.

The cluster ISA test `sw/vme/isaTests/tile_punning.c` compares RTL readback
against an independent software implementation of the specification mapping.
The current coverage is:

| Requirement | Coverage |
| --- | --- |
| Fixed byte mapping between TEW8, TEW16, and TEW32 | Complete 3 x 3 write/read view matrix over the full tile state |
| TSS ignored tile-specifier bits | All 16 encodings for TEW16 and TEW32, with both row and column stores |
| Tile load/store instruction EEW | Mismatched instruction-EEW and `mtype.TEW` case |
| Vector/tile moves across TEW views | Both transfer directions on representative TEW pairs |
| Tile zero aliases | TEW8, TEW16, and TEW32 views with TEW8 full-state readback |
| Context save and restore | TEW8 state saved/restored through the mandatory TEW32 view, then checked through all three views |
| `vl`, `vstart`, and tail behavior | Not yet covered by the tile-punning test |
| Reserved encodings and illegal-instruction behavior | Not yet covered by the tile-punning test |

Simulation assertions at both the Spatz controller and VME ingress verify
that wider-TEW TSS aliases are canonical at the integration boundary and that
full-tile destinations are naturally aligned.  Mover and tile-LSU accumulator
accesses share `tile_address_decoder.sv`, eliminating independent copies of
the punning equations.  Its standalone test exhaustively checks all 12,288
TEW/tile/row/column combinations.  The combinational formal harness under
`formal/` proves the same mapping for arbitrary supported inputs with Yosys
SAT, without requiring a separate SymbiYosys installation.

Run the proof from `hw/ip/vme/formal` with:

```sh
yosys-0.25 yosys -q -s tile_address_decoder.ys
```

## Standalone smoke test

The standalone test models eight memory ports with one-cycle responses.
It checks all 28 aligned TEW8/16/32 zero operations by reading every raw tile
row, partial writes to cleared and live words, every LSU row prefix and all columns with independent
row readback, empty transfers, unaligned rows at all seven nonzero byte
offsets with guard bytes, context discard, a VRF round
trip with delayed grant and response, every mover row and column at all
three widths, partial moves with nonzero `vstart`, two dependent FP16 SDOTP commands with FP32 accumulation, and a 1 × 9
MAC that spans two spatial beats.
The scoreboard test checks cross-width aliases, concurrent completions,
MAC forwarding, and ID reuse while a consumer remains queued.

Run these commands from the IP directory with a configured Questa license.

```sh
mkdir -p build
cd build
vlib work
bender -d .. script vsim -t vme_test --vlog-arg="-sv -svinputport=compat -work work" > compile.tcl
vsim -c -do 'source compile.tcl; quit -f'
for top in tb_vme tb_vme_scoreboard tb_tile_address_decoder; do
  vsim -c "$top" -do 'run -all; quit -f'
done
```
