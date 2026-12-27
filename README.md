# `uplc-fpga` — Untyped Plutus Core on TinyFPGA BX (`iCE40LP8K-CM81`)

Hardware Untyped Plutus Core (UPLC 1.0.0 / 1.1.0) evaluation, direct UPLC-to-Verilog-2005 compilation, and 100%-on-chip classical + post-quantum cryptographic verification on a **$49 Lattice `iCE40LP8K-CM81` FPGA** ([TinyFPGA BX](https://www.crowdsupply.com/tinyfpga/tinyfpga-ax-bx): 7,680 LUT4s, 32 × 4 Kb EBRs = 16 KB BRAM, 16 MHz MEMS oscillator, 1 MB SPI Flash), built with a 100% open-source toolchain (`yosys`, `nextpnr-ice40`, `icestorm`, `verilator`, `clang`/`lld`, `rustc`, Nix Flakes).

## Three On-Silicon Architectures

1. **`uplc-cek-bx` ([`hw/cek/`](hw/cek/)) — Custom Hardware UPLC 1.1.0 CEK Machine**
   - Microcoded hardware CEK evaluator (zero soft CPU) over an **832-LUT** Full-Speed USB-CDC ACM shell (`VID:PID 1209:2101`).
   - Exact multi-limb BigInt (`divideInteger`/`modInteger` floor vs `quotientInteger`/`remainderInteger` trunc), full Plutus `Data` (`serialiseData` Plutus-exact CBOR), hardware mark-sweep GC, and real folded hardware `sha2_256`, `blake2b_256`, and `blake2b_224`.
   - Verified bit-exact across **238 Verilator tests / 292 checks** against `uplcrane` and the Python reference CEK oracle, and verified 100% cycle-exact on physical TinyFPGA BX silicon across all 21 golden UPLC 1.1.0 contracts (~0.16–0.22 ms USB round trip).

2. **`uplc2rtl` ([`compiler/uplc2rtl/`](compiler/uplc2rtl/)) — Direct UPLC → Verilog-2005 Compiler**
   - Zero-dependency Rust compiler lowering `.uplc` / `.flat` smart contracts and loops (`Z1`/`Z2`) directly into zero-heap synthesizable Verilog-2005 gates with automatic builtin tree-shaking and fail-closed diagnostics.
   - Evaluates Cardano **Vesting** and **Escrow** validators in **2 clock cycles** (**39–44 ns** @ routed Fmax, **>22M evals/s**) and **`fib(36)`** in **38 cycles** (**743 ns** @ 51.12 MHz — **42,638× fewer cycles** than hardware CEK and **15.5× faster** than Apple Silicon `uplcrane` JIT at **~12,800× lower energy per eval**).
   - Verified bit-exact across **171 Verilator differential cases**.

3. **`uplc-pq-xip-bx` ([`hw/xip/`](hw/xip/), [`fw/crypto_xip/`](fw/crypto_xip/), [`hw/crypto/`](hw/crypto/)) — RV32I SPI-Flash XIP Crypto & QuantumDingo PQ Coprocessor**
   - Tiny RV32I core executing directly out of TinyFPGA BX 1 MB SPI Flash (`0x50000+`, `109,008 B` freestanding image, `7,152 / 8,192 B` statically verified peak RAM across all 156 linked functions) with folded hardware `sha256_core` and `keccak_core` (`Keccak-f[1600]`: SHAKE128/256, `sha3_256`, `keccak_256`) MMIO accelerators.
   - **100% on-chip classical Plutus V3:** `sha2_256`, `sha3_256`, `keccak_256`, `ripemd_160`, `verifyEd25519Signature` (RFC 8032), `verifyEcdsaSecp256k1Signature` (CIP-49), `verifySchnorrSecp256k1Signature` (BIP-340), and `bls12_381_G1_{add,neg,scalarMul,equal,compress,uncompress,hashToGroup}` (plus G2/pairing in firmware).
   - **100% on-chip Post-Quantum (QuantumDingo):** `SLH-DSA-SHA2-128s` (FIPS 205, streamed over hardware SHA-256), `FN-DSA-512` (zero-FP 14-bit integer NTT `q=12289` + hardware SHAKE256), and `ML-DSA-44/65/87` (FIPS 204, 23-bit integer NTT `q=8380417` with on-the-fly $\hat{A}_{i,j}$ row streaming in `<= 6 KB` BRAM).
   - Verified end-to-end on physical TinyFPGA BX silicon (`33/33` hash, QuantumDingo PQ, classical Plutus V3, and BLS12-381 G1 vectors + `700/700` USB-CDC stress frames, zero errors).

4. **Strict Fail-Closed Guarantee & Host CLI ([`cli/uplc-bx/`](cli/uplc-bx/))**
   - Zero host-CPU cryptographic fallback: any unwired builtin returns `STATUS_ERR_UNSUPPORTED` (`0x06`) with the offending builtin ID.
   - Zero-dependency Rust host CLI (`uplc-bx`) supporting USB-CDC serial and `--sim` Verilator targets, chunked `CMD_LOAD` / `CMD_STREAM` PQ streaming, `--synth` flow, and safe dry-run-by-default `flash`.

## TinyFPGA BX (`iCE40LP8K-CM81`) Synthesis & PnR Results

All bitstreams are placed and routed with `nextpnr-ice40 --lp8k --package cm81` and packed with `icepack -s` (SPI Flash deep-sleep disabled), passing both the 16 MHz core and 48 MHz Full-Speed USB clock domains with zero timing violations:

| Bitstream (`132 KB`) | Logic Cells (`/ 7,680`) | EBRs (`/ 32`) | Core Fmax (16 MHz target) | USB Fmax (48 MHz target) |
|---|---:|---:|---:|---:|
| `build/uplc-cek-bx.bin` (USB-CDC + CEK + BigInt + Data + SHA-256 + BLAKE2b) | 7,280 (94%) | 32 (100%) | 36.52 MHz (PASS) | 52.02 MHz (PASS) |
| `build/uplc-pq-xip-bx.bin` (USB-CDC + RV32I SPI XIP + SHA-256 + Keccak) | 6,755 (87%) | 25 (78%) | 38.30 MHz (PASS) | 49.67 MHz (PASS) |
| `build/fib-rtl-bx.bin` (`uplc2rtl` Fibonacci Z1 loop + USB-CDC) | 2,720 (35%) | 2 (6%) | 51.19 MHz (PASS) | 54.21 MHz (PASS) |
| `build/vesting-rtl-bx.bin` (`uplc2rtl` Cardano Vesting + USB-CDC) | 3,187 (41%) | 2 (6%) | 47.62 MHz (PASS) | 51.22 MHz (PASS) |
| `build/escrow-rtl-bx.bin` (`uplc2rtl` Cardano Escrow + USB-CDC) | 3,898 (50%) | 2 (6%) | 53.75 MHz (PASS) | 54.27 MHz (PASS) |
| `build/hashlock-rtl-bx.bin` (`uplc2rtl` tree-shaken SHA-256 + USB-CDC) | 6,799 (88%) | 4 (12%) | 43.16 MHz (PASS) | 50.37 MHz (PASS) |

## Headline Head-to-Head Benchmarks

100% bit-exact output parity verified against `uplcrane` (2-tier Rust JIT), `pluc` (native C CEK), and `tests/golden/ref_cek.py` on Apple Silicon. Full tables and methodology in [`bench/RESULTS.md`](bench/RESULTS.md).

| Workload | `uplc2rtl` Cycles | `uplc2rtl` @ Fmax | `uplc-cek-bx` Cycles | `uplc2rtl` vs CEK | `uplcrane` Baseline (run) | `uplcrane` JIT-Fast (run) | `pluc` C CEK |
|---|---:|---:|---:|---:|---:|---:|---:|
| **fib(36)** | 38 | **743 ns** (1.35M/s) | 1,620,241 | **42,638×** | 11.54 µs | 10.54 µs | 5.18 ms |
| **vesting (accept)** | 2 | **44 ns** (22.7M/s) | 34,681 | **17,340×** | 14.62 µs | 14.83 µs | 5.38 ms |
| **escrow (accept pay)** | 2 | **39 ns** (25.6M/s) | 65,689 | **32,844×** | 15.54 µs | 13.50 µs | 4.95 ms |
| **hashlock sha2_256** | 140 | **3.25 µs** (307K/s) | 18,865 | **135×** | 16.50 µs | 17.83 µs | 5.89 ms |
| **SLH-DSA-SHA2-128s** *(live BX silicon)* | — | **566 ms** @ 16 MHz (`237 ms` @ Fmax) | *(XIP)* | — | *(7,888 B streamed, live silicon PASS)* | — | — |
| **FN-DSA-512** *(live BX silicon)* | — | **714 ms** @ 16 MHz (`298 ms` @ Fmax) | *(XIP)* | — | *(1,563 B streamed, live silicon PASS)* | — | — |
| **ML-DSA-44 / 65 / 87** *(live BX silicon)* | — | **3.46 / 6.13 / 10.83 s** @ 16 MHz | *(XIP)* | — | *(up to 38,579 B, <=6 KB RAM, live PASS)* | — | — |

## Quick Start

```sh
# Enter reproducible open-source FPGA + Rust + Verilator + RV32I toolchain shell
nix develop

# Run all verification suites (USB-CDC, crypto, RV32I XIP, CEK, uplc2rtl, uplc-bx CLI)
make test-all

# Build RV32I SPI-Flash XIP firmware + synthesize & PnR all 6 TinyFPGA BX bitstreams
make fw-xip
make synth-all

# Reproduce head-to-head benchmarks + live E2E streamed PQ verification
python3 bench/run_benchmarks.py
```

### Flashing Physical TinyFPGA BX

Press the reset button on the [TinyFPGA BX](https://www.crowdsupply.com/tinyfpga/tinyfpga-ax-bx) to enter bootloader mode (`VID:PID 1209:2100`), then flash using `scripts/flash_bx.py` (uses direct libusb on interface 1 on macOS — bypassing both the macOS `AppleUSBACMControl` `/dev/cu.usbmodem*` hang and upstream `tinyprog`'s `is_kernel_driver_active(1)` skip — and falls back to `tinyprog` on Linux; finishes in ~4–8 s):

```sh
# Hardware UPLC 1.1.0 CEK machine
nix develop -c python3 scripts/flash_bx.py -p build/uplc-cek-bx.bin
# (or: make flash-cek)

# Direct Verilog-2005 Fibonacci / Vesting / Escrow / Hash-Lock validator
nix develop -c python3 scripts/flash_bx.py -p build/vesting-rtl-bx.bin
# (or: make flash-vesting / make flash-fib)

# Phase 2 RV32I SPI-Flash XIP Crypto + QuantumDingo PQ (firmware @ 0x50000 + bitstream @ 0x28000 in one pass)
nix develop -c python3 scripts/flash_bx.py -u hw/xip/build/crypto_xip.bin -a 0x50000 -p build/uplc-pq-xip-bx.bin
# (or: make flash-pq-xip)

# Or via uplc-bx CLI (automatically uses scripts/flash_bx.py on macOS; --dry-run by default):
cargo run --release --manifest-path cli/uplc-bx/Cargo.toml -- \
  flash build/uplc-pq-xip-bx.bin --userdata hw/xip/build/crypto_xip.bin --addr 0x50000 --yes
```

After flashing, TinyFPGA BX resets into the user image (`VID:PID 1209:2101`) and responds to `uplc-bx`:

```sh
cargo run --release --manifest-path cli/uplc-bx/Cargo.toml -- info
cargo run --release --manifest-path cli/uplc-bx/Cargo.toml -- run examples/fib36.flat
```

## Documentation & Audit Trail

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — Hardware & compiler architecture overview.
- [`docs/PROTOCOL.md`](docs/PROTOCOL.md) — USB-CDC v1 wire framing, CRC-16/CCITT-FALSE, `UPLC-IMG`, `CMD_STREAM`, and XIP MMIO specification.
- [`docs/reviews/ASTRA-REVIEW-UPLC-FPGA.md`](docs/reviews/ASTRA-REVIEW-UPLC-FPGA.md) — Independent 4-domain hardware, firmware, compiler, and CLI security/correctness audit (all 22 findings fixed and regression-tested).
- [`bench/RESULTS.md`](bench/RESULTS.md) — Complete head-to-head benchmark tables and reproduction guide.
