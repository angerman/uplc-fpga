#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
out=../../hw/xip/build
timeout 90 python3 prepare_blst.py
mkdir -p "$out"
objects=()
for file in start.S main.c runtime.c ripemd160.c ed25519.c verify.c pq.c bls.c; do
    obj="$out/${file%.*}.o"
    timeout 60 clang --target=riscv32-unknown-none-elf -march=rv32i -mabi=ilp32 \
        -ffreestanding -nostdlib -Os -fno-delete-null-pointer-checks -fstack-usage \
        -fdata-sections -ffunction-sections -msmall-data-limit=0 -std=c11 -Wall \
        -Wextra -pedantic -Werror=vla -c "$file" -o "$obj"
    objects+=("$obj")
done
timeout 30 ld.lld --gc-sections --no-relax -T rom.ld "${objects[@]}" -o "$out/crypto_xip.elf"
timeout 30 llvm-objcopy -O binary "$out/crypto_xip.elf" "$out/crypto_xip.bin"
size=$(wc -c < "$out/crypto_xip.bin")
echo "crypto_xip.bin $size bytes"
((size > 0 && size <= 700 * 1024))
