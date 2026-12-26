#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
timeout 120 verilator --binary --timing -j 2 -Wno-TIMESCALEMOD \
    -MAKEFLAGS "CXX=$(command -v c++) LINK=$(command -v c++)" \
    --top-module cpu_test --Mdir build/cpu cpu_test.v rv32i_xip_cpu.v > build/cpu.log
timeout 10 build/cpu/Vcpu_test
timeout 480 verilator --binary --timing -j 2 -Wno-TIMESCALEMOD \
    -MAKEFLAGS "CXX=$(command -v c++) LINK=$(command -v c++)" \
    --top-module shell_test --Mdir build/shell shell_test.v pq_xip_engine.v \
    spi_flash_model.v rv32i_xip_cpu.v spi_flash_xip.v crypto_xip_coproc.v \
    ../crypto/{sha256_core,keccak_core}.v > build/shell.log
timeout 60 build/shell/Vshell_test
