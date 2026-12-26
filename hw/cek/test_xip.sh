#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1-} != --inside ]]; then
    exec timeout -k 10 900 nix develop -c bash hw/cek/test_xip.sh --inside
fi
hw=${TRACK2_HW:-hw}
x=$hw/xip
mkdir -p hw/cek/build
iverilog -g2012 -s xip_tb -o hw/cek/build/xip "-DCEK_FLASH=\"$x/build/crypto_xip.bin\"" \
    hw/cek/{uplc_cek_engine,sim/xip_tb}.v "$hw"/crypto/{keccak,sha256}_core.v \
    "$x"/{crypto_xip_coproc,rv32i_xip_cpu,spi_flash_xip,spi_flash_model}.v
vvp hw/cek/build/xip
