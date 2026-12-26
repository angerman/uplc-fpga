#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1-} != --inside ]]; then
    exec timeout -k 10 1800 nix develop -c bash hw/cek/test_cek.sh --inside
fi
dir=hw/cek
export PATH="$NIX_CC/bin:$PATH"
mkdir -p "$dir/build"
python3 -B "$dir/assemble.py"
python3 -B "$dir/sim/vectors.py" > "$dir/build/vectors"
rtl=(--top-module uplc_cek_engine "$dir/uplc_cek_engine.v" "$dir/sim/hashes.sv")
verilator --lint-only "${rtl[@]}"
verilator --cc --exe --build -j 4 --Mdir "$dir/build/obj" "${rtl[@]}" "$PWD/$dir/sim/sim_cek_tb.cpp" > "$dir/build/compile.log"
"$dir/build/obj/Vuplc_cek_engine" < "$dir/build/vectors"
