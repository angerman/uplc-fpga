#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=hw/xip/build
mkdir -p "$out"
sources="hw/xip/rv32i_xip_cpu.v hw/xip/spi_flash_xip.v hw/crypto/sha256_core.v hw/crypto/keccak_core.v hw/xip/crypto_xip_coproc.v"
for top in "${@:-crypto_xip_coproc}"; do
    case "$top" in
        rv32i_xip_cpu) cpu=1; lut=1100; ebr=3 ;;
        crypto_xip_coproc) cpu=0; lut=4500; ebr=22 ;;
        *) exit 2 ;;
    esac
    f="$out/$top"
    timeout 600 yosys -ql "$f.log" -p "read_verilog $sources; synth_ice40 -top $top -json $f.json; check -assert"
    python3 - "$f.json" "$top" "$lut" "$ebr" <<'PY'
import collections, json, sys
path, top, max_lut, max_ebr = sys.argv[1:]
with open(path) as f:
    counts = collections.Counter(c['type'] for c in json.load(f)['modules'][top]['cells'].values())
lut, ebr = counts['SB_LUT4'], sum(n for k,n in counts.items() if k.startswith('SB_RAM40_4K'))
print(f'{top} {lut} LUT4, {ebr} EBR')
if not (0 < lut <= int(max_lut) and 0 < ebr <= int(max_ebr)):
    sys.exit("resource limit exceeded")
PY
    timeout 600 yosys -ql "$f.pads.log" -p "read_verilog $sources hw/xip/timing_top.v; chparam -set CPU_ONLY $cpu timing_top; synth_ice40 -top timing_top -json $f.pads.json; check -assert"
    hooks=()
    if [[ $cpu == 0 ]]; then hooks=(--pre-place hw/xip/constant_lut.py); fi
    timeout 600 nextpnr-ice40 --lp8k --package cm81 --pcf hw/bx/pins_xip.pcf \
        --seed 2 --freq 16 "${hooks[@]}" --json "$f.pads.json" --asc "$f.asc" > "$f.place.log" 2>&1 || { tail -15 "$f.place.log"; exit 1; }
    grep 'Max frequency' "$f.place.log" | tail -1
    timeout 120 icepack "$f.asc" "$f.bin"
    timeout 180 icetime -d lp8k -c 16 "$f.asc" | tee "$f.tim"
done
