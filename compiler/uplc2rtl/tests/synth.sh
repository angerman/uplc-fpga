#!/usr/bin/env bash
set -euo pipefail
cd "$1"
for name in fib vesting escrow; do
    core=${name}_core
    # For byte-wide gates use LUT logic. This also avoids nextpnr 0.8
    # packing a comparator input into the carry cell it feeds.
    mapping=-nocarry
    if [[ $name == fib ]]; then mapping=; fi
    timeout 300 yosys -ql "$name.log" -p "read_verilog $core.v; synth_ice40 $mapping -top $core -json $core.json"
    timeout 300 yosys -ql "$name-probe.log" -p "read_verilog -DCORE=$core $core.v ../../tests/probe.v; synth_ice40 $mapping -top probe -json $name.json"
    netlist=$name.json
    if [[ $name == fib ]]; then
        netlist=$name-tied.json
        python3 ../../tests/tie_high.py "$name.json" "$netlist"
    fi
    timeout 360 nextpnr-ice40 --lp8k --package cm81 --freq 48 --json "$netlist" --asc "$name.asc" >"$name.pnr.log" 2>&1 || { grep -E "ERROR|Max frequency" "$name.pnr.log"; exit 1; }
    timeout 20 icepack "$name.asc" "$name.bin"
    grep "Max frequency" "$name.pnr.log" | tail -1
    timeout 120 icetime -d lp8k -i -c 48 "$name.asc" | tee "$name.tim"
    python3 - "$core" <<'PY'
import json,sys,collections
core=sys.argv[1]
cells=collections.Counter(c['type'] for c in json.load(open(core+'.json'))['modules'][core]['cells'].values())
lut=cells['SB_LUT4']
ebr=sum(n for k,n in cells.items() if 'RAM' in k)
print(f'{core}: {lut} LUT4, {ebr} EBR')
assert 0 < lut <= 900 and ebr==0
PY
done
