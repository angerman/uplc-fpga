# uplc-bx

Run from the repository root. The only Rust dependency is the local
[uplc2rtl](../../compiler/uplc2rtl/) crate. The flake supplies the build tools,
Python oracle, Verilator and tinyprog.

```sh
timeout 1800 nix develop -c cargo test --manifest-path cli/uplc-bx/Cargo.toml
timeout 1200 cli/uplc-bx/sim/build_sims.sh
bx=cli/uplc-bx/target/debug/uplc-bx
sim=cli/uplc-bx/build/sim
timeout 10 "$bx" info --sim "$sim/sim_cek_bx" --json
timeout 90 "$bx" run examples/fib_fn.flat --args int:36 --sim "$sim/sim_cek_bx"
timeout 90 "$bx" run examples/fib_fn.uplc --args int:36 --sim "$sim/sim_fib_rtl" --json
timeout 90 "$bx" run examples/vesting_validator.flat --sim "$sim/sim_vesting_rtl" \
    --args bs:aaaa int:10 --args bs:aaaa,int:11
```

The tests build all three simulators automatically. The standalone script also
builds the CLI. Simulators use the [wire protocol](../../docs/PROTOCOL.md) over
stdin and stdout with one request outstanding. They exercise the shell from
the byte interface onward. The CEK simulator reads the checked-in control ROM
and uses the hardware hash engines.

## Board commands

```sh
timeout 10 "$bx" ping hello
timeout 10 "$bx" info --port /dev/ttyACM0
timeout 10 "$bx" reset
timeout 120 "$bx" run examples/fib36.flat --json
```

With no transport flag the CLI looks for a single `/dev/cu.usbmodem*` on macOS
or `/dev/ttyACM*` on Linux. Use `--port DEV` to select one. The serial link
uses raw 115200 8N1. Each exchange has a 5 second deadline, extended to
60 seconds for execution.

`run` checks device capabilities first. CEK receives the complete v1 image
in acknowledged chunks of up to 510 bytes. **Fixed RTL executes the design
already on the device.** The file argument is unused in that mode. Check
the build tag with `info` before running. Use up to 16 arguments in a
512-byte block. Accepted forms are `int:-1`, `bs:00ff`, `bool:true`,
`bool:false` and `unit`, separated by commas, spaces or repeated `--args`.

For a [PQ engine](../../hw/xip/README.md) with a shell that accepts
`CMD_STREAM` while busy, use `run fixed --args int:224,bs:abcd --stream record.bin`.
The first Int64 supplies the builtin ID (0–255) and the ByteString carries
the mailbox data. The client sends EXEC, waits for an acknowledgement of
each 508-byte or smaller chunk, then reads RESULT. An empty file sends one
empty FIRST|FINAL chunk. The 60-second execution deadline includes streaming.

Exit code 0 indicates success, 1 a host or wire failure and 2 an engine
error or validator rejection. Engine errors retain timing and counters.
In JSON, BigInts are decimal strings, byte strings have a `0x` prefix, unit is
`"()"` and errors have a null value. `host_ms` covers the EXEC exchange alone.
`silicon_us` divides the shell's cycle count by the advertised MHz, including
in simulation.

## Compile and flash

```sh
dir=cli/uplc-bx/build/fib
timeout 1500 nix develop -c "$bx" compile examples/fib_fn.uplc --out "$dir" \
    --name fib --clock-mhz 16 --synth
timeout 30 nix develop -c "$bx" flash "$dir/fib-rtl-bx.bin" --dry-run
```

Omit `--synth` to generate just the core, board top and manifest. The module
name defaults to the input stem with hyphens replaced by underscores.
Synthesis uses the source checkout, shared board constraints and any extra
RTL listed by the compiler. At 48 MHz the core shares the USB PLL, so
`clock48.py` updates the packed clock constraint. Designs that use
`--enable-xip` and instantiate the coprocessor require separate firmware.

Synthesis uses carries with the shared `hw/xip/constant_lut.py` hook
and falls back to LUTs if the hook is absent. Every final nextpnr clock
must pass and the IceTime estimate must meet the core target. After timing
passes, `icepack -s` keeps flash awake and the CLI atomically replaces
the bitstream. Flash checks the LP8K size range, sync header and programmer
availability. It prints the command by default. Only `--yes` invokes tinyprog.
Use `--port DEV` to select the bootloader serial port.
