#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -z ${IN_NIX_SHELL:-} ]]; then
    exec timeout 86400 nix develop -c bash hw/xip/test_xip.sh "$@"
fi
fw/crypto_xip/build.sh
timeout 120 python3 fw/crypto_xip/tests/stack.py
timeout 120 verilator --lint-only --top-module pq_xip_engine hw/xip/pq_xip_engine.v \
    hw/xip/{crypto_xip_coproc,rv32i_xip_cpu,spi_flash_xip}.v hw/crypto/{sha256_core,keccak_core}.v
hw/xip/shell_test.sh
hw/xip/sim.sh
cd hw/xip
fw=../../fw/crypto_xip
python3 "$fw/pq_vectors.py" > build/pq.vec
case "${1:-all}" in
    all) cat smoke.vec build/pq.vec "$fw/classical.vec" "$fw/bls.vec" > build/run.vec ;;
    smoke)
        timeout 720 python3 "$fw/tests/classical.py" --rtl
        cp smoke.vec build/run.vec ;;
    *[!0-9]*) echo "usage: test_xip.sh [all|smoke|decimal-id]" >&2; exit 2 ;;
    *) awk -v id="$1" '$1==id' smoke.vec build/pq.vec "$fw/classical.vec" "$fw/bls.vec" > build/run.vec ;;
esac
timeout 79200 build/obj/Vsim < build/run.vec | tee build/run.log
test "$(wc -l < build/run.log)" -eq "$(wc -l < build/run.vec)"
if [[ ${1:-all} == all ]]; then
    ./place.sh rv32i_xip_cpu crypto_xip_coproc
fi
