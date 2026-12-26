#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/../../.."
cli=cli/uplc-bx
if [[ ${1-} != --inside ]]; then
    exec timeout -k 10 1200 nix develop -c bash "$cli/sim/build_sims.sh" --inside
fi
export PATH="$NIX_CC/bin:$PATH"
dir="$PWD/$cli/build/sim"
mkdir -p "$dir"
# Cargo tests pass their own executable. Standalone builds use the same CLI.
bx=${2-}
if [[ -z $bx ]]; then
    timeout 120 cargo build --offline --locked --manifest-path "$cli/Cargo.toml" --target-dir "$cli/target"
    bx="$cli/target/debug/uplc-bx"
fi
build_sim() {
    local name=$1
    shift
    timeout -k 10 360 verilator --cc --exe --build -j 3 --top-module sim_bx \
        --Mdir "$dir/obj_$name" -o "$dir/sim_$name" -CFLAGS -std=c++17 \
        "$cli/sim/sim_bx.sv" hw/bx/{bx_shell_core,proto_framer,led_status}.v \
        "$PWD/$cli/sim/sim_bx_stdio.cpp" "$@" >"$dir/$name.log" 2>&1 || {
            tail -40 "$dir/$name.log" >&2
            return 1
        }
}
build_sim cek_bx -DCEK hw/cek/uplc_cek_engine.v hw/crypto/{sha256,blake2b}_core.v
for name in fib_fn vesting_validator; do
    timeout 30 "$bx" compile "examples/$name.flat" --out "$dir"
    caps=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["caps"])' "$dir/${name}_manifest.json")
    tag=$(printf '%-8.8s' "$name" | tr '[:lower:]' '[:upper:]')
    build_sim "${name%%_*}_rtl" "-DENGINE=${name}_core" "-DCAPS=$caps" "-DTAG=\"$tag\"" "$dir/${name}_core.v"
done
