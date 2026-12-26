#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1-} != --inside && ${UPLC_FPGA_ROOT-} != "$PWD" ]]; then
    exec timeout -k 10 1800 nix develop -c bash hw/cek/test_cek.sh --inside
fi
dir=hw/cek
export PATH="$NIX_CC/bin:$PATH"
mkdir -p "$dir/build"
python3 -B "$dir/assemble.py"
python3 -B "$dir/sim/vectors.py" > "$dir/build/vectors"
run_suite() {
    local model=$1
    shift
    local rtl=(--top-module uplc_cek_engine "$dir/uplc_cek_engine.v" "$@")
    echo "CEK hash backend: $model"
    verilator --lint-only "${rtl[@]}"
    verilator --cc --exe --build -j 4 --Mdir "$dir/build/$model" "${rtl[@]}" \
        "$PWD/$dir/sim/sim_cek_tb.cpp" > "$dir/build/compile-$model.log"
    "$dir/build/$model/Vuplc_cek_engine" < "$dir/build/vectors"
}
run_suite models "$dir/sim/hashes.sv"
run_suite hardware hw/crypto/sha256_core.v hw/crypto/blake2b_core.v
