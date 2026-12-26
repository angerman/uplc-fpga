# `uplc-fpga` Architecture Overview

Two complementary Lattice iCE40LP8K-CM81 (TinyFPGA BX) hardware realizations of **Untyped Plutus Core (UPLC 1.0.0 & 1.1.0)** sharing one USB-CDC framing shell, wire protocol, hardware crypto cores, Phase 2 SPI-Flash XIP crypto coprocessor, host CLI, and golden differential test suite.

## Target Hardware Budget (TinyFPGA BX — `iCE40LP8K-CM81`)

- **Logic:** 7,680 LUT4s
- **Memory:** 32 × 4Kb EBRs = 16 KB total Block RAM (no SPRAM on LP8K)
- **Clocking:** 16 MHz MEMS oscillator on `B2` → `SB_PLL40_CORE` generating **48 MHz** for USB Full-Speed (12 Mbps) and **16 MHz** core clock (via `SB_GB` + safe 2-FF CDC inside `hw/bx/bx_shell.v`).
- **Board I/O:** `CLK` (`B2`), `LED` (`B3`), `USB_P` (`B4`), `USB_N` (`A4`), `USB_PU` (`A3`), plus onboard 1 MB SPI Flash (`SPI_SS` `F7`, `SPI_SCK` `G7`, `SPI_IO0` `G6`, `SPI_IO1` `H7`) for Phase 2 XIP firmware at `0x50000+`.

## Strict Fail-Closed Security Rule

Never fake cryptography or silently call back to the host CPU. Any builtin not wired in a given bitstream fails closed with `STATUS_ERR_UNSUPPORTED` carrying the offending Plutus FLAT builtin tag ID (`UNSUPPORTED_BUILTIN(id)`).

## Monorepo Layout & Track Ownership

| Path | Track | Responsibility |
|---|---|---|
| `flake.nix`, `Makefile`, `hw/bx/pins*.pcf`, `hw/bx/pll_48mhz.v`, `docs/`, `examples/`, `tests/golden/` | Track 0 (Bootstrap) | Nix toolchain, TinyFPGA BX constraints & PLL, wire protocol & RTL contracts, golden `.uplc`/`.flat` suite, reference CEK oracle |
| `hw/bx/` | Track 1 | Full-Speed USB-CDC ACM core (`≤ 1,200` LUTs @ 48 MHz), CDC bridge, `proto_framer.v`, `led_status.v`, `bx_shell.v`, Verilator PHY & shell testbenches |
| `hw/crypto/` & `hw/xip/` | Track 2 (Crypto & Phase 2 XIP) | Phase 1 folded `sha256_core.v` (`≤ 700` LUTs), folded `blake2b_core.v` (256 & 224, `≤ 1,300` LUTs), serial multi-limb `bigint_alu.v`; Phase 2 `~900–1,100` LUT RV32I SPI-Flash XIP crypto coprocessor (`0x50000+`) + freestanding RV32I firmware (`Ed25519`, `secp256k1 ECDSA/Schnorr`, `keccak_256`, `sha3_256`, `ripemd_160`, `bls12_381_*`) + Verilator SPI-Flash model |
| `hw/cek/` | Track 3 (`uplc-cek-bx`) | General-purpose hardware UPLC 1.0.0/1.1.0 CEK machine in synthesizable Verilog-2005 with multi-limb BigInt, Plutus `Data`, folded hashes, Phase 2 XIP trap hook, bounded-memory GC (`≤ 7,680` LUTs total, `≤ 32` EBRs) |
| `compiler/uplc2rtl/` | Track 4 (`uplc2rtl`) | Direct UPLC (`.uplc`/`.flat`) → Verilog-2005 gate compiler in pure Rust (zero-heap single-cycle-per-iteration `Z1`/`Z2` loop FSMs, Cardano validators, builtin tree-shaking, fail-closed diagnostics) |
| `cli/uplc-bx/` | Track 5 (`uplc-bx`) | Host USB-CDC & Verilator `--sim` CLI (`info`, `run`, `compile`, `flash`) + end-to-end integration tests |
