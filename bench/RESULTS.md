# `uplc-fpga` Head-to-Head UPLC Evaluator Benchmark Report

- **Host:** `macOS-26.5.2-arm64-arm-64bit` (`arm64`, Apple Silicon)
- **Target FPGA:** [TinyFPGA BX](https://www.crowdsupply.com/tinyfpga/tinyfpga-ax-bx) — Lattice `iCE40LP8K-CM81` (7,680 LUT4s, 32 × 4Kb EBRs = 16 KB BRAM, ~30 mW typical core power, $49 board)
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
| `build/uplc-cek-bx.bin` (USB-CDC + CEK + BigInt + Data + SHA-256 + BLAKE2b) | 7,280 (94%) | 32 (100%) | 36.52 MHz (PASS) | 52.02 MHz (PASS) |
| `build/uplc-pq-xip-bx.bin` (USB-CDC + RV32I SPI XIP + SHA-256 + Keccak) | 6,755 (87%) | 25 (78%) | 38.30 MHz (PASS) | 49.67 MHz (PASS) |
| `build/fib-rtl-bx.bin` (`uplc2rtl` Fibonacci Z1 loop + USB-CDC) | 2,720 (35%) | 2 (6%) | 51.19 MHz (PASS) | 54.21 MHz (PASS) |
| `build/vesting-rtl-bx.bin` (`uplc2rtl` Cardano Vesting + USB-CDC) | 3,187 (41%) | 2 (6%) | 47.62 MHz (PASS) | 51.22 MHz (PASS) |
| `build/escrow-rtl-bx.bin` (`uplc2rtl` Cardano Escrow + USB-CDC) | 3,898 (50%) | 2 (6%) | 53.75 MHz (PASS) | 54.27 MHz (PASS) |
| `build/hashlock-rtl-bx.bin` (`uplc2rtl` tree-shaken SHA-256 + USB-CDC) | 6,799 (88%) | 4 (12%) | 43.16 MHz (PASS) | 50.37 MHz (PASS) |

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

100% on-chip execution directly out of TinyFPGA BX 1 MB SPI Flash (`0x50000+`, `109,008 B` firmware, `7,152 / 8,192 B` max RAM across all 156 linked functions), accelerated by folded hardware `sha256_core` and `keccak_core` MMIO engines. Verified both in Verilator SPI-Flash XIP and on live physical TinyFPGA BX silicon over USB-CDC.

| Builtin / Verifier | ID | Stream Bytes | Exact Cycles | Time @ 16 MHz | Time @ 38.30 MHz Fmax | Verification Source |
|---|---:|---:|---:|---:|---:|---|
| **sha2_256 ("abc")** | `18` | 0 | 6,872 | 0.429 ms | 0.179 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **sha3_256 ("abc")** | `19` | 0 | 51,236 | 3.202 ms | 1.338 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **keccak_256 ("abc")** | `71` | 0 | 47,983 | 2.999 ms | 1.253 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **ripemd_160 ("abc")** | `86` | 0 | 161,656 | 10.104 ms | 4.221 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **SLH-DSA-SHA2-128s (FIPS 205, accept)** | `224` | 7,888 | 9,058,908 | 566.182 ms | 236.525 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **FN-DSA-512 (Falcon-512, accept)** | `225` | 1,563 | 11,422,898 | 713.931 ms | 298.248 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **FN-DSA-512 (Falcon-512, tampered reject)** | `225` | 1,563 | 7,656,873 | 478.555 ms | 199.918 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **ML-DSA-44 (FIPS 204, accept)** | `226` | 10,644 | 55,287,856 | 3455.491 ms | 1443.547 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **ML-DSA-65 (FIPS 204, accept)** | `227` | 21,261 | 98,101,154 | 6131.322 ms | 2561.388 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **ML-DSA-87 (FIPS 204, accept)** | `228` | 38,579 | 173,226,854 | 10826.678 ms | 4522.894 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **verifyEcdsaSecp256k1Signature (accept)** | `52` | 0 | 249,534,749 | 15595.922 ms | 6515.268 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **verifySchnorrSecp256k1Signature (BIP-340)** | `53` | 0 | 249,138,355 | 15571.147 ms | 6504.918 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **verifyEd25519Signature (RFC 8032)** | `21` | 0 | 920,913,454 | 57557.091 ms | 24044.738 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **bls12_381_G1_neg** | `55` | 0 | 290,584,765 | 18161.548 ms | 7587.070 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **bls12_381_G1_add** | `54` | 0 | 590,041,394 | 36877.587 ms | 15405.781 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |
| **bls12_381_G1_scalarMul** | `56` | 0 | 832,526,304 | 52032.894 ms | 21736.979 ms | Live physical TinyFPGA BX silicon (16 MHz USB-CDC, uplc-bx) |

## 5. Physical TinyFPGA BX Silicon Verification & Measurements

- **Board:** Physical TinyFPGA BX (`iCE40LP8K-CM81`, 16 MHz MEMS clock, USB-CDC `1209:2101` at `/dev/cu.usbmodem12201`).
- **macOS Direct-Libusb Flash (`scripts/flash_bx.py`):** Flashed `crypto_xip.bin` (`0x50000`) + `uplc-pq-xip-bx.bin` (`0x28000`) and booted in **6.76 s**.
- **USB-CDC Link Reliability Stress:** **500/500** exact 64 B ZLP PINGs (216.0 ms) + **200/200** multi-packet 519 B bulk frames (321.7 ms) — **0 errors, 0 stalls**.
- **Hardware CEK (`uplc-cek-bx.bin`):** All 21 golden UPLC 1.1.0 contracts verified 100% cycle-exact vs Verilator on physical silicon (~0.16–0.22 ms USB round trip).

### Measured Live-Silicon `uplc-pq-xip-bx` Results (16 MHz Real Board over USB-CDC)

| Category | Builtin / Test Case | ID | Stream Bytes | Exact Silicon Cycles | Silicon Time (16 MHz) | Host Wall Time (incl. USB) | Result |
|---|---|---:|---:|---:|---:|---:|---|
| Hash | **sha2_256 ("abc")** | `18` | 0 | 6,872 | 0.429 ms | 0.62 ms | PASS |
| Hash | **sha3_256 ("abc")** | `19` | 0 | 51,236 | 3.202 ms | 3.41 ms | PASS |
| Hash | **keccak_256 ("abc")** | `71` | 0 | 47,983 | 2.999 ms | 3.19 ms | PASS |
| Hash | **ripemd_160 ("abc")** | `86` | 0 | 161,656 | 10.104 ms | 10.31 ms | PASS |
| QuantumDingo PQ | **SLH-DSA-SHA2-128s (valid accept)** | `224` | 7,888 | 9,058,908 | 566.18 ms | 566.4 ms | PASS (`True`) |
| QuantumDingo PQ | **SLH-DSA-SHA2-128s (tampered reject)** | `224` | 7,888 | 9,479,559 | 592.47 ms | 592.7 ms | PASS (`False`) |
| QuantumDingo PQ | **FN-DSA-512 (valid accept)** | `225` | 1,563 | 11,422,898 | 713.93 ms | 714.2 ms | PASS (`True`) |
| QuantumDingo PQ | **FN-DSA-512 (tampered reject)** | `225` | 1,563 | 7,656,873 | 478.55 ms | 478.7 ms | PASS (`False`) |
| QuantumDingo PQ | **ML-DSA-44 (valid accept)** | `226` | 10,644 | 55,287,856 | 3455.49 ms | 3455.9 ms | PASS (`True`) |
| QuantumDingo PQ | **ML-DSA-44 (tampered reject)** | `226` | 10,644 | 54,943,686 | 3433.98 ms | 3434.2 ms | PASS (`False`) |
| QuantumDingo PQ | **ML-DSA-65 (valid accept)** | `227` | 21,261 | 98,101,154 | 6131.32 ms | 6131.5 ms | PASS (`True`) |
| QuantumDingo PQ | **ML-DSA-65 (tampered reject)** | `227` | 21,261 | 98,221,663 | 6138.85 ms | 6139.1 ms | PASS (`False`) |
| QuantumDingo PQ | **ML-DSA-87 (valid accept)** | `228` | 38,579 | 173,226,854 | 10826.68 ms | 10826.9 ms | PASS (`True`) |
| QuantumDingo PQ | **ML-DSA-87 (tampered reject)** | `228` | 38,579 | 173,218,285 | 10826.14 ms | 10826.4 ms | PASS (`False`) |
| QuantumDingo PQ | **FN-DSA-512 (early-reject byte 0 drain)** | `225` | 1,563 | 74,378 | 4.65 ms | 4.9 ms | PASS (`False`) |
| QuantumDingo PQ | **ML-DSA-44 (early-reject z[0] drain)** | `226` | 10,644 | 1,177,031 | 73.56 ms | 73.8 ms | PASS (`False`) |
| Classical Plutus V3 | **verifyEd25519Signature (RFC 8032, valid)** | `21` | 0 | 920,913,454 | 57557.09 ms | 57558.2 ms | PASS (`True`) |
| Classical Plutus V3 | **verifyEd25519Signature (tampered)** | `21` | 0 | 920,867,718 | 57554.23 ms | 57554.8 ms | PASS (`False`) |
| Classical Plutus V3 | **verifyEcdsaSecp256k1Signature (valid)** | `52` | 0 | 249,534,749 | 15595.92 ms | 15601.5 ms | PASS (`True`) |
| Classical Plutus V3 | **verifyEcdsaSecp256k1Signature (tampered)** | `52` | 0 | 238,606,499 | 14912.91 ms | 14913.4 ms | PASS (`False`) |
| Classical Plutus V3 | **verifyEcdsaSecp256k1Signature (CIP-49 zero sig -> False)** | `52` | 0 | 21,934,552 | 1370.91 ms | 1371.7 ms | PASS (`False`) |
| Classical Plutus V3 | **verifyEcdsaSecp256k1Signature (r >= n -> ERR_EVAL)** | `52` | 0 | 21,933,335 | 1370.83 ms | 1371.4 ms | PASS (`ERR_EVAL`) |
| Classical Plutus V3 | **verifySchnorrSecp256k1Signature (BIP-340, valid)** | `53` | 0 | 249,138,355 | 15571.15 ms | 15571.7 ms | PASS (`True`) |
| Classical Plutus V3 | **verifySchnorrSecp256k1Signature (tampered)** | `53` | 0 | 249,641,497 | 15602.59 ms | 15603.2 ms | PASS (`False`) |
| BLS12-381 | **bls12_381_G1_add** | `54` | 0 | 590,041,394 | 36877.59 ms | 36878.1 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_neg** | `55` | 0 | 290,584,765 | 18161.55 ms | 18161.9 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_scalarMul** | `56` | 0 | 832,526,304 | 52032.89 ms | 52033.5 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_equal (True)** | `57` | 0 | 580,766,051 | 36297.88 ms | 36298.4 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_equal (False)** | `57` | 0 | 580,766,051 | 36297.88 ms | 36298.5 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_compress** | `58` | 0 | 290,574,257 | 18160.89 ms | 18161.3 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_uncompress** | `59` | 0 | 290,574,258 | 18160.89 ms | 18161.3 ms | PASS (`OK`) |
| BLS12-381 | **bls12_381_G1_uncompress (invalid -> ERR_EVAL)** | `59` | 0 | 21,570 | 1.35 ms | 1.6 ms | PASS (`ERR_EVAL`) |
| BLS12-381 | **bls12_381_G1_hashToGroup** | `60` | 0 | 333,332,856 | 20833.30 ms | 20833.6 ms | PASS (`OK`) |

### Flashing Commands (macOS Direct-Libusb Safe via `scripts/flash_bx.py`)

Tap the TinyFPGA BX reset button to enter bootloader `1209:2100`, then:
```sh
# Hardware UPLC 1.1.0 CEK machine:
nix develop -c python3 scripts/flash_bx.py -p build/uplc-cek-bx.bin
# Direct Verilog-2005 Fibonacci / Vesting / Escrow / Hash-Lock:
nix develop -c python3 scripts/flash_bx.py -p build/fib-rtl-bx.bin
nix develop -c python3 scripts/flash_bx.py -p build/vesting-rtl-bx.bin
# Phase 2 RV32I SPI-Flash XIP Crypto + QuantumDingo PQ (firmware @ 0x50000 + bitstream @ 0x28000 in one pass):
nix develop -c python3 scripts/flash_bx.py -u hw/xip/build/crypto_xip.bin -a 0x50000 -p build/uplc-pq-xip-bx.bin
# Or via uplc-bx CLI (automatically uses scripts/flash_bx.py on macOS; --dry-run by default):
uplc-bx flash build/uplc-pq-xip-bx.bin --userdata hw/xip/build/crypto_xip.bin --addr 0x50000 --yes
```

## 6. Reproducing These Benchmarks

```sh
nix develop -c python3 bench/run_benchmarks.py
nix develop -c python3 bench/run_hardware.py       # live physical TinyFPGA BX verification
```
