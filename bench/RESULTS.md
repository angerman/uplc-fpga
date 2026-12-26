# `uplc-fpga` Head-to-Head UPLC Evaluator Benchmark Report

- **Host:** `macOS-26.5.2-arm64-arm-64bit` (`arm64`, Apple Silicon)
- **Target FPGA:** TinyFPGA BX — Lattice `iCE40LP8K-CM81` (7,680 LUT4s, 32 × 4Kb EBRs = 16 KB BRAM, ~30 mW typical core power, $38 board)
- **Parity Gate:** **100% bit-exact output parity** asserted across every evaluator (`uplc2rtl`, `uplc-cek-bx`, `uplcrane` ×4 modes, `pluc`, and `ref_cek.py`) on identical `.flat` inputs.

## 1. Evaluators Discovered & Benchmarked

| Evaluator | Implementation | Status |
|---|---|---|
| **`uplc2rtl`** | Direct UPLC → Verilog-2005 zero-heap gates on `iCE40LP8K-CM81` | **Benchmarked** (Verilator `bx_shell_core` cycles + routed `nextpnr-ice40` Fmax) |
| **`uplc-cek-bx`** | Custom hardware UPLC 1.1.0 CEK machine (microcoded, no RISC-V) on `iCE40LP8K-CM81` | **Benchmarked** (Verilator `bx_shell_core` cycles w/ real SHA-256 & BLAKE2b + routed Fmax) |
| **`uplc-pq-xip-bx`** | RV32I SPI-Flash XIP (`0x50000+`) + hardware SHA-256 & Keccak-f[1600] MMIO on `iCE40LP8K-CM81` | **Benchmarked** (Verilator SPI-Flash XIP incl. live E2E `uplc-bx --sim --stream` SLH-DSA-SHA2-128s & FN-DSA-512) |
| **`uplcrane`** | 2-tier Rust Pure JIT (Baseline, Lazy, Eager, JIT-Fast) on Apple Silicon | **Benchmarked** (`/Users/angerman/Projects/zw3rk/uplcrane/target/release/uplcrane`) |
| **`pluc`** | Native C UPLC CEK evaluator on Apple Silicon | **Benchmarked** (`/Users/angerman/Projects/zw3rk/pluc-claude-code/bin/pluc`) |
| **`ref_cek.py`** | Python 3 reference UPLC 1.1.0 CEK evaluator on Apple Silicon | **Benchmarked** (`tests/golden/ref_cek.py`) |
| `aiken` / Haskell `uplc` | External CLI evaluators | Not installed in `PATH` on this host |

## 2. Integrated TinyFPGA BX (`iCE40LP8K-CM81`) Resource & Timing Summary

All bitstreams packed with `icepack -s` (SPI flash deep-sleep disabled), `nextpnr-ice40 --lp8k --package cm81` with carry chains + `hw/xip/constant_lut.py`, and zero timing violations.

| Bitstream (`132 KB`) | Logic Cells (`/ 7,680`) | EBRs (`/ 32`) | Core Fmax (16 MHz target) | USB Fmax (48 MHz target) |
|---|---:|---:|---:|---:|
| `build/uplc-cek-bx.bin` (USB-CDC + CEK + BigInt + Data + SHA-256 + BLAKE2b) | 7,235 (94%) | 32 (100%) | 34.17 MHz (PASS) | 54.75 MHz (PASS) |
| `build/uplc-pq-xip-bx.bin` (USB-CDC + RV32I SPI XIP + SHA-256 + Keccak) | 6,738 (87%) | 25 (78%) | 39.21 MHz (PASS) | 55.22 MHz (PASS) |
| `build/fib-rtl-bx.bin` (`uplc2rtl` Fibonacci Z1 loop + USB-CDC) | 2,669 (34%) | 2 (6%) | 51.12 MHz (PASS) | 55.19 MHz (PASS) |
| `build/vesting-rtl-bx.bin` (`uplc2rtl` Cardano Vesting + USB-CDC) | 3,154 (41%) | 2 (6%) | 45.63 MHz (PASS) | 56.67 MHz (PASS) |
| `build/escrow-rtl-bx.bin` (`uplc2rtl` Cardano Escrow + USB-CDC) | 3,836 (49%) | 2 (6%) | 50.76 MHz (PASS) | 54.29 MHz (PASS) |
| `build/hashlock-rtl-bx.bin` (`uplc2rtl` tree-shaken SHA-256 + USB-CDC) | 6,733 (87%) | 4 (12%) | 43.01 MHz (PASS) | 53.22 MHz (PASS) |

## 3. Head-to-Head Compute & Smart-Contract Execution Latency

Pure on-silicon compute times (`cycles / clock`) are shown separately from USB Full-Speed CDC transport round-trip overhead (~0.2–1.0 ms per USB-FS 1 ms frame). `uplcrane` reports internal JIT `run` latency (excluding cold compile) alongside cold `decode+compile+run` total; `pluc` and `ref_cek.py` report median end-to-end wall-clock latency.

| Workload | `uplc2rtl` Cycles | `uplc2rtl` @ 16 MHz | `uplc2rtl` @ Fmax | `uplc-cek-bx` Cycles | `uplc-cek-bx` @ 16 MHz | `uplc2rtl` vs CEK | `uplcrane` Baseline (run / cold) | `uplcrane` JIT-Fast (run / cold) | `pluc` C CEK (wall) | `ref_cek.py` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **fib(20)** | 22 | 1.38 µs | **430 ns** | 860,993 | 53.81 ms | **39,136×** | 11.00 µs / 38.43 µs | 10.21 µs / 644.46 µs | 3.78 ms | 399.21 µs |
| **fib(36)** | 38 | 2.38 µs | **743 ns** | 1,620,241 | 101.27 ms | **42,638×** | 11.54 µs / 42.17 µs | 10.54 µs / 658.13 µs | 5.18 ms | 901.42 µs |
| **sum_to(100)** | 102 | 6.38 µs | — | 4,287,081 | 267.94 ms | **42,030×** | 13.67 µs / 47.83 µs | 12.79 µs / 686.50 µs | 4.74 ms | 1.81 ms |
| **factorial(12)** | 71 | 4.44 µs | — | 7,577,121 | 473.57 ms | **106,720×** | 13.83 µs / 51.88 µs | 12.54 µs / 714.38 µs | 4.94 ms | 304.25 µs |
| **gcd(48, 18)** | 203 | 12.69 µs | — | 6,041,833 | 377.61 ms | **29,763×** | 19.96 µs / 72.46 µs | 22.38 µs / 1.06 ms | 7.26 ms | 219.79 µs |
| **vesting (accept)** | 2 | 125 ns | **44 ns** | 34,681 | 2.17 ms | **17,340×** | 14.62 µs / 51.42 µs | 14.83 µs / 357.87 µs | 5.38 ms | 108.62 µs |
| **vesting (reject signer)** | 2 | 125 ns | **44 ns** | 21,677 | 1.35 ms | **10,838×** | 15.50 µs / 56.58 µs | 16.29 µs / 416.75 µs | 5.68 ms | 94.50 µs |
| **escrow (accept pay)** | 2 | 125 ns | **39 ns** | 65,689 | 4.11 ms | **32,844×** | 15.54 µs / 55.12 µs | 13.50 µs / 490.71 µs | 4.95 ms | 206.75 µs |
| **hashlock sha2_256 (accept)** | 140 | 8.75 µs | **3.25 µs** | 18,865 | 1.18 ms | **135×** | 16.50 µs / 56.96 µs | 17.83 µs / 264.08 µs | 5.89 ms | 54.50 µs |
| **hashlock blake2b_256 (accept)** | 1,556 | 97.25 µs | — | 20,277 | 1.27 ms | **13×** | 15.71 µs / 50.09 µs | 13.08 µs / 216.91 µs | 4.61 ms | 50.54 µs |
| **crypto_hashes (sha2+b2b256+224)** | *(dynamic/CEK-only)* | — | — | 51,833 | 3.24 ms | — | 17.58 µs / 53.96 µs | 22.50 µs / 451.75 µs | 6.55 ms | 162.92 µs |
| **bigint_divmod (128-bit)** | *(dynamic/CEK-only)* | — | — | 7,548,653 | 471.79 ms | — | 20.62 µs / 65.50 µs | 19.54 µs / 403.17 µs | 5.36 ms | 115.83 µs |
| **plutus_data_ops (Data+CBOR)** | *(dynamic/CEK-only)* | — | — | 71,885 | 4.49 ms | — | 18.33 µs / 52.62 µs | 20.92 µs / 417.83 µs | 4.79 ms | 134.58 µs |
| **fib10_rec (double recursion)** | *(dynamic/CEK-only)* | — | — | 6,538,025 | 408.63 ms | — | 14.50 µs / 48.46 µs | 12.00 µs / 663.08 µs | 4.49 ms | 2.43 ms |

### Throughput & Power-Normalized Efficiency (`uplc2rtl` on ~30 mW iCE40LP8K vs ~15 W Apple Silicon)

| Workload | Clock Basis | `uplc2rtl` Pure Silicon Throughput | `uplc2rtl` Latency vs `uplcrane` Baseline Run | Energy / Eval (`uplc2rtl` @ 30 mW) | Est. Energy / Eval (Host @ 15 W `uplcrane` run) |
|---|---|---:|---:|---:|---:|
| **fib(20)** | 51.12 MHz (routed Fmax) | **2,325,581 evals/s** | **25.6× faster** | **12.9 nJ** | 165.0 µJ |
| **fib(36)** | 51.12 MHz (routed Fmax) | **1,345,895 evals/s** | **15.5× faster** | **22.3 nJ** | 173.1 µJ |
| **sum_to(100)** | 16.00 MHz (board crystal) | **156,863 evals/s** | **2.1× faster** | **191.2 nJ** | 205.1 µJ |
| **factorial(12)** | 16.00 MHz (board crystal) | **225,327 evals/s** | **3.1× faster** | **133.1 nJ** | 207.4 µJ |
| **gcd(48, 18)** | 16.00 MHz (board crystal) | **78,815 evals/s** | **1.6× faster** | **380.6 nJ** | 299.4 µJ |
| **vesting (accept)** | 45.63 MHz (routed Fmax) | **22,727,273 evals/s** | **332.3× faster** | **1.3 nJ** | 219.3 µJ |
| **vesting (reject signer)** | 45.63 MHz (routed Fmax) | **22,727,273 evals/s** | **352.3× faster** | **1.3 nJ** | 232.5 µJ |
| **escrow (accept pay)** | 50.76 MHz (routed Fmax) | **25,641,026 evals/s** | **398.5× faster** | **1.2 nJ** | 233.1 µJ |
| **hashlock sha2_256 (accept)** | 43.01 MHz (routed Fmax) | **307,220 evals/s** | **5.1× faster** | **97.6 nJ** | 247.5 µJ |
| **hashlock blake2b_256 (accept)** | 16.00 MHz (board crystal) | **10,283 evals/s** | 6.2× slower | **2.92 µJ** | 235.7 µJ |

## 4. Phase 2 On-Chip RV32I SPI-Flash XIP Crypto & QuantumDingo PQ Performance

100% on-chip execution directly out of TinyFPGA BX 1 MB SPI Flash (`0x50000+`, `108,984 B` firmware, `7,152 / 8,192 B` max RAM across all 156 linked functions), accelerated by folded hardware `sha256_core` and `keccak_core` MMIO engines. Includes live end-to-end `uplc-bx --sim --stream` verification through `bx_shell_core`, `proto_framer`, `pq_xip_engine`, and the asleep-by-default `spi_flash_model` (`0xAB` wake-up).

| Builtin / Verifier | ID | Stream Bytes | Exact Cycles | Time @ 16 MHz | Time @ 39.21 MHz Fmax | Verification Source |
|---|---:|---:|---:|---:|---:|---|
| **sha2_256 ("abc")** | `18` | 0 | 6,872 | 0.429 ms | 0.175 ms | Live E2E uplc-bx --sim -> bx_shell_core -> pq_xip_engine |
| **sha3_256 ("abc")** | `19` | 0 | 53,316 | 3.332 ms | 1.360 ms | Live E2E uplc-bx --sim -> bx_shell_core -> pq_xip_engine |
| **keccak_256 ("abc")** | `71` | 0 | 53,451 | 3.341 ms | 1.363 ms | Live E2E uplc-bx --sim -> bx_shell_core -> pq_xip_engine |
| **ripemd_160 ("abc")** | `86` | 0 | 164,422 | 10.276 ms | 4.193 ms | Live E2E uplc-bx --sim -> bx_shell_core -> pq_xip_engine |
| **SLH-DSA-SHA2-128s (FIPS 205, accept)** | `224` | 7,888 | 8,814,554 | 550.910 ms | 224.804 ms | Live E2E uplc-bx --sim --stream -> bx_shell_core -> asleep flash -> pq_xip_engine |
| **FN-DSA-512 (Falcon-512, accept)** | `225` | 1,563 | 11,000,455 | 687.528 ms | 280.552 ms | Live E2E uplc-bx --sim --stream -> bx_shell_core -> asleep flash -> pq_xip_engine |
| **FN-DSA-512 (Falcon-512, tampered reject)** | `225` | 1,563 | 7,232,111 | 452.007 ms | 184.446 ms | Live E2E uplc-bx --sim --stream -> bx_shell_core -> asleep flash -> pq_xip_engine |
| **ML-DSA-44 (FIPS 204, accept)** | `226` | 10,644 | 52,857,718 | 3303.607 ms | 1348.067 ms | Verilator SPI-Flash XIP + hardware SHAKE128/256 MMIO (hw/xip/test_xip.sh) |
| **ML-DSA-65 (FIPS 204, accept)** | `227` | 21,261 | 94,829,123 | 5926.820 ms | 2418.493 ms | Verilator SPI-Flash XIP + hardware SHAKE128/256 MMIO (hw/xip/test_xip.sh) |
| **ML-DSA-87 (FIPS 204, accept)** | `228` | 38,579 | 168,402,289 | 10525.143 ms | 4294.881 ms | Verilator SPI-Flash XIP + on-the-fly A_hat row streaming (<=6 KB RAM) |
| **verifyEcdsaSecp256k1Signature (accept)** | `52` | 0 | 249,534,605 | 15595.913 ms | 6364.055 ms | Verilator SPI-Flash XIP (CIP-49 low-S + 0-sig compliant) |
| **verifySchnorrSecp256k1Signature (BIP-340)** | `53` | 0 | 249,138,861 | 15571.179 ms | 6353.962 ms | Verilator SPI-Flash XIP + hardware SHA-256 MMIO |
| **verifyEd25519Signature (RFC 8032)** | `21` | 0 | 920,913,039 | 57557.065 ms | 23486.688 ms | Verilator SPI-Flash XIP |
| **bls12_381_G1_neg** | `55` | 0 | 423,884,223 | 26492.764 ms | 10810.615 ms | Verilator SPI-Flash XIP |
| **bls12_381_G1_add** | `54` | 0 | 859,547,907 | 53721.744 ms | 21921.650 ms | Verilator SPI-Flash XIP |
| **bls12_381_G1_scalarMul** | `56` | 0 | 1,207,055,423 | 75440.964 ms | 30784.377 ms | Verilator SPI-Flash XIP |

## 5. Physical Hardware Status (`/dev/cu.usbmodem124401`)

- Detected USB device: `/dev/cu.usbmodem124401` (`VID=0x1209`, `PID=0x2100`, TinyFPGA BX Bootloader).
- Read-only `tinyprog --pyserial -c /dev/cu.usbmodem124401 -m` timed out waiting for bootloader flash response (the board requires a physical reset button tap to re-enter active bootloader metadata window before flashing, and flashing was not forced unattended).
- All bitstreams are ready to flash with zero further edits once the board reset button is tapped:
  ```sh
  # Flash hardware UPLC 1.1.0 CEK machine:
  nix develop -c tinyprog --pyserial -c /dev/cu.usbmodem124401 -d 1209:2100 -p build/uplc-cek-bx.bin
  # Or flash direct Verilog-2005 Fibonacci / Vesting / Escrow / Hash-Lock:
  nix develop -c tinyprog --pyserial -c /dev/cu.usbmodem124401 -d 1209:2100 -p build/fib-rtl-bx.bin
  nix develop -c tinyprog --pyserial -c /dev/cu.usbmodem124401 -d 1209:2100 -p build/vesting-rtl-bx.bin
  # Or flash Phase 2 RV32I SPI-Flash XIP Crypto + QuantumDingo PQ (firmware at 0x50000 + bitstream at 0x28000):
  nix develop -c tinyprog --pyserial -c /dev/cu.usbmodem124401 -d 1209:2100 -u hw/xip/build/crypto_xip.bin -a 0x50000
  nix develop -c tinyprog --pyserial -c /dev/cu.usbmodem124401 -d 1209:2100 -p build/uplc-pq-xip-bx.bin
  ```
- After flashing, TinyFPGA BX re-enumerates as USB-CDC `1209:2101` (`/dev/cu.usbmodem*`) and responds directly to `uplc-bx info` and `uplc-bx run`.

## 6. Reproducing These Benchmarks

```sh
nix develop -c python3 bench/run_benchmarks.py
```
