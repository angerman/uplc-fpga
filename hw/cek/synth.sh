#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1-} != --inside && ${UPLC_FPGA_ROOT-} != "$PWD" ]]; then
    exec timeout -k 10 1800 nix develop -c bash hw/cek/synth.sh --inside
fi
dir=hw/cek
b=$dir/build
python3 -B "$dir/assemble.py"
verilator --lint-only --top-module cek_standalone_top "$dir/uplc_cek_engine.v" "$dir/cek_standalone_top.v"
yosys -ql "$b/engine.log" -p "
    read_verilog $dir/uplc_cek_engine.v
    chparam -set ENABLE_SHA256 0 -set ENABLE_BLAKE2B 0 uplc_cek_engine
    synth_ice40 -nocarry -top uplc_cek_engine -json $b/engine.json
    select -assert-none t:*LATCH* t:*latch*"
yosys -ql "$b/fixture.log" -p "
    read_verilog -defer $dir/uplc_cek_engine.v $dir/cek_standalone_top.v
    synth_ice40 -nocarry -top cek_standalone_top -json $b/fixture.json"
nextpnr-ice40 --lp8k --package cm81 --freq 16 --seed 1 --json "$b/fixture.json" --asc "$b/cek.asc" >"$b/pnr.log" 2>&1
grep -E 'ICESTORM_(LC|RAM): +[0-9]+/|Max frequency' "$b/pnr.log"
icepack "$b/cek.asc" "$b/cek.bin"
icetime -d lp8k -c 16 "$b/cek.asc" | tee "$b/timing.log"
python3 -B - "$b/engine.json" <<'PY'
from collections import Counter
import json, sys
cells = json.load(open(sys.argv[1]))['modules']['uplc_cek_engine']['cells']
counts = Counter(cell['type'] for cell in cells.values())
print(counts)
assert counts['SB_LUT4'] <= 4600 and counts['SB_RAM40_4K'] <= 26
PY
