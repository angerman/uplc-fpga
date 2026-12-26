#!/usr/bin/env bash
# Run inside the project nix develop shell.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
if [[ $# == 0 ]]; then set -- sha256_core blake2b_core; fi
for core in "$@"; do
    case $core in
        sha256_core)
            limit=700
            # Exercise the physical carry chains with Yosys' iCE40 models.
            flags=(-DSYNTHESIS -DNO_ICE40_DEFAULT_ASSIGNMENTS -Wno-TIMESCALEMOD
                   -Wno-GENUNNAMED -v "$(yosys-config --datdir)/ice40/cells_sim.v")
            ;;
        blake2b_core) limit=1300; flags=(-CFLAGS -DTEST_BLAKE2B) ;;
        *) exit 2 ;;
    esac
    echo "=== $core ==="
    timeout 240 verilator -MAKEFLAGS "CXX=$(command -v c++) LINK=$(command -v c++)" -Wall --cc --exe --build --top-module "$core" \
        --Mdir "build/$core" -j 2 "${flags[@]}" "$core.v" "$PWD/hash_test.cpp" \
        >"build/$core.build.log"
    python3 - "$core" <<'PY' | timeout 60 "build/$core/V$core"
import hashlib
import sys

for n in (0, 1, 3, 55, 56, 63, 64, 65, 112, 119, 120, 127, 128, 129, 255, 256, 511, 65535):
    msg = b'abc' if n == 3 else bytes(i & 255 for i in range(n))
    if n in (56, 112):
        width = n // 14
        msg = b"".join(bytes(range(i, i + width)) for i in range(97, 111))
    if sys.argv[1] == 'sha256_core':
        print(n, 32, hashlib.sha256(msg).hexdigest(), msg.hex() or "-")
    else:
        for size in (32, 28):
            print(n, size, hashlib.blake2b(msg, digest_size=size).hexdigest(), msg.hex() or "-")
PY
    timeout 240 yosys -ql "build/$core.log" -p \
        "read_verilog $core.v; synth_ice40 -top $core -json build/$core.json; check -assert"
    python3 - "$core" "$limit" <<'PY'
import collections
import json
import sys

core, limit = sys.argv[1:]
with open(f"build/{core}.json") as source:
    cells = json.load(source)["modules"][core]["cells"]
counts = collections.Counter(c["type"] for c in cells.values())
luts = counts["SB_LUT4"]
ebrs = sum(n for k, n in counts.items() if k.startswith("SB_RAM40_4K"))
print(f"{core}: {luts} LUT4, {ebrs} EBR")
if not 0 < luts <= int(limit):
    sys.exit(f"{core} outside LUT4 budget of {limit}")
PY
done
