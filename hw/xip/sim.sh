#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
timeout 480 verilator -MAKEFLAGS "CXX=$(command -v c++) LINK=$(command -v c++)" \
    --cc --exe --build -j 2 -O3 -CFLAGS '-O3' --top-module sim --Mdir build/obj \
    -Wno-TIMESCALEMOD sim.v spi_flash_model.v rv32i_xip_cpu.v spi_flash_xip.v \
    crypto_xip_coproc.v ../crypto/sha256_core.v ../crypto/keccak_core.v "$PWD/sim.cpp" >build/verilator.log
