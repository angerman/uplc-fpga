# uplc2rtl

Compile text UPLC or raw Plutus Flat into a dedicated Verilog-2005 TinyFPGA BX engine. The Rust library and CLI use only the standard library.

From the repository root, run

```sh
timeout 180 nix develop -c cargo run --offline --manifest-path compiler/uplc2rtl/Cargo.toml -- \
    examples/fib_fn.flat --name fib --out compiler/uplc2rtl/target/fib --clock-mhz 48
timeout 1800 nix develop -c cargo test --manifest-path compiler/uplc2rtl/Cargo.toml
```

The CLI defaults to the input stem and 16 MHz. It emits `fib_core.v`, `fib_bx_top.v` and `fib_manifest.json`. Use the shared shell and USB sources from `hw/bx/` and add the repository-relative paths in `additional_files`. Only contracts that use Phase 2 operations need `--enable-xip`, the four additional SPI pins in `hw/bx/pins_xip.pcf`, and firmware at flash address `0x50000`. Other tops use `hw/bx/pins.pcf`.

## Library

```rust,no_run
use uplc2rtl::{compile_file, Options, Result};

fn build() -> Result<()> {
    let options = Options { name: "fib".into(), clock_mhz: 48, ..Options::default() };
    let design = compile_file("examples/fib_fn.uplc", &options)?;
    design.write_to("compiler/uplc2rtl/target/fib")
}
```

`compile_source(source, &options)` accepts text or bytes. Both entry points inspect the content. The output exposes `core`, `top`, `manifest`, `params`, `result`, `used` (Flat tags), and `files` without writing to disk. `parse` and `decode` expose the shared AST.

## Hardware domain

* Leading lambdas specify CMD_EXEC arguments in source order. Only Int64, Bool, Unit and ByteString (up to 256 bytes) have wire encodings. Send the exact envelope in [the protocol](../../docs/PROTOCOL.md). An empty payload or a two-byte zero header runs a closed program. A bad count, type, flag, address, length or Boolean reports status 7.
* Static beta reduction and constructor cases use call-by-value semantics. Delays are forced on the selected path. A single saturated tail loop becomes simultaneous register updates. Nested loops, effectful initializers, non-tail recursion, escaping functions and ambiguous types fail at compile time.
* Scalar arithmetic uses checked signed 64-bit operations. Overflow reports evaluation failure. A literal outside that range selects 512-bit signed arithmetic through the shared limb ALU. BigInt results use 64 little-endian bytes. Integer register widths are fixed. Multiplication uses shift-add. Division distinguishes floor and truncation, including for negative divisors.
* Dynamic byte strings are bounded. Equality operands default to 32 bytes and hash or mailbox inputs to 128 bytes. Loop registers and muxes widen at compile time to fit all incoming values. Use the inferred bounds in the manifest. Hashing honors backpressure. The synchronous result port reads one byte per address cycle.
* The frontend reads lists, pairs, strings and Plutus Data. The hardware subset rejects unsupported constants and builtins. XIP emits a mailbox request and propagates device errors. Even with `--enable-xip`, the compiler rejects Fp12 operations (68–70) and streaming PQ verifiers (224–228).
* The frontend limits nesting to 128 levels. Input files are raw Flat or UTF-8 UPLC 1.0.0 or 1.1.0.

## Verification

`cargo test --test frontend --test compiler` runs the Rust checks. The full test command also uses the flake's Python, Verilator, C++ toolchain, Yosys, nextpnr-ice40, icepack and IceTime. Hardware tests take longer than the Rust build. The differential harness reads the golden manifest and shares one Verilator build across independently generated modules. Only the test harness uses the known-answer hash models in `tests/sim_stubs`.

`tests/synth.sh` measures cells on each standalone engine. The internal bus exceeds the CM81 pin count, so timing uses a separate probe with independent argument inputs and registered parity on result buses. The probe excludes the USB shell. The validator mapping uses LUT comparators. The Fibonacci timing netlist uses a dedicated constant-high cell to avoid a self-fed carry LUT in nextpnr 0.8. Both nextpnr and IceTime check 48 MHz on the routed design. Reports and bitstreams stay under `target/synthesis/`.
