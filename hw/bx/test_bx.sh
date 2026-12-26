#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1:-} != --in-nix ]]; then
    exec timeout -k 15 2400 nix develop -c bash hw/bx/test_bx.sh --in-nix
fi
cd hw/bx
# The flake also provides bare-metal clang. Use the wrapped host compiler
# (including the Darwin SDK and libc++ headers) for Verilator.
export PATH="$(dirname "$(command -v c++)"):$PATH"
mkdir -p build
run() {
    local tag=$1 budget=$2
    shift 2
    printf 'Running %s\n' "$tag"
    timeout -k 10 "$budget" "$@" >"build/$tag.log" 2>&1 || {
        tail -30 "build/$tag.log" >&2
        return 1
    }
}

run lint 60 verilator --lint-only --top-module bx_loopback_top *.v
run verilog 60 iverilog -g2005 -DVERILATOR -s bx_loopback_top -tnull *.v
run mailbox 60 iverilog -g2005 -s cdc_tb -o build/cdc sim/cdc_tb.v cdc_byte_sync.v
timeout 60 vvp build/cdc
run fixed 60 iverilog -g2005 -s fixed_tb -o build/fixed sim/fixed_tb.v bx_shell_core.v proto_framer.v led_status.v
timeout 60 vvp build/fixed

run shell 420 verilator --cc --exe --build -j 3 --top-module bx_shell_core \
    --Mdir build/shell "-GDESIGN_ID=64'h43454b2d42580000" "-GBUILD_TAG=64'h5445535420202020" \
    "-GBRAM_KB=16'd15" "-GLUT_EST=16'd4660" "-GMAX_PROG_BYTES=16'd4096" \
    -GFRAME_TIMEOUT_CYCLES=256 -GCAPS=267 -GLED_TICK_CYCLES=4 bx_shell_core.v proto_framer.v led_status.v \
    "$PWD/sim/sim_shell_tb.cpp"
timeout 60 build/shell/Vbx_shell_core

run phy 420 verilator --cc --exe --build -j 3 --top-module usb_cdc_core \
    --Mdir build/phy usb*.v "$PWD/sim/sim_usb_phy_tb.cpp"
timeout 60 build/phy/Vusb_cdc_core

# The pinned nextpnr can fold its constant-high LUT into a carry cell
# fed by the same net. IceTime sees a loop there. Use LUT arithmetic for
# both measurements so the routed bitstream also has a usable report.
run usb-yosys 360 yosys -p \
    'read_verilog usb*.v; synth_ice40 -top usb_cdc_core -nocarry -json build/usb.json; check -assert'
run yosys 420 yosys -p \
    'read_verilog *.v; synth_ice40 -top bx_loopback_top -nocarry -json build/top.json; check -assert'
run pnr 600 nextpnr-ice40 --lp8k --package cm81 --pcf pins.pcf --pre-pack clocks.py \
    --json build/top.json --asc build/top.asc --report build/timing.json
grep -E '^Warning:|warnings, [0-9]+ errors' build/pnr.log || true
run icepack 90 icepack -s build/top.asc build/top.bin
run icetime 180 icetime -d lp8k -mtr build/top.rpt -c 16 build/top.asc
cat build/icetime.log
timeout 60 python3 - <<'PY'
from collections import Counter
import json
from pathlib import Path

def read(name):
    return json.loads(Path(f"build/{name}.json").read_text())

for file, module, limit in [("usb", "usb_cdc_core", 1200), ("top", "bx_loopback_top", 2200)]:
    cells = read(file)["modules"][module]["cells"]
    counts = Counter(cell["type"] for cell in cells.values())
    lut = counts["SB_LUT4"]
    ram = counts["SB_RAM40_4K"]
    print(f"{module}: {lut}/{limit} LUT4, {ram} EBR")
    if not 0 < lut <= limit or any("LATCH" in kind.upper() for kind in counts):
        raise SystemExit(f"invalid synthesis for {module}")
    if ram != (2 if file == "top" else 1):
        raise SystemExit("expected one EBR for USB and one for the frame buffer")

clocks = read("timing")["fmax"]
for domain, target in [("clk_usb", 48), ("clk_core", 16)]:
    entries = [entry for name, entry in clocks.items() if domain in name]
    if len(entries) != 1 or abs(entries[0]["constraint"] - target) > 0.01:
        raise SystemExit(f"missing or incorrect {domain} constraint: {clocks}")
    speed = entries[0]["achieved"]
    if not speed >= target:
        raise SystemExit(f"{domain} failed timing at {target} MHz")
    print(f"PASS {domain} {speed:.2f} MHz (target {target} MHz)")
PY
