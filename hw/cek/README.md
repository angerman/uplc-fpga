# uplc-cek-bx

Run from the repository root.

- `hw/cek/test_cek.sh` enters the flake, assembles the control ROM, runs Verilator lint, then compares the RTL with the golden manifest and additional probes. It reads each FLAT program with `tests/golden/ref_cek.py`. Consecutive contract calls use the same loaded program, including repeated calls without a reset. The same vectors run twice. The first pass uses DPI models backed by Python's hashlib. The second links the synthesizable SHA-256 and BLAKE2b cores. Verilator also checks that successful executions leave the micro-return stack empty.
- `hw/cek/synth.sh` measures the engine with all crypto disabled, checks the LUT, EBR and latch limits, and routes the serial-pin fixture for LP8K-CM81 at 16 MHz. Yosys reports the engine in `build/engine.log` and the fixture in `build/fixture.log`. nextpnr and icetime report the routed fixture in `build/pnr.log` and `build/timing.log`. The fixture bitstream is for timing only.
- `hw/cek/test_xip.sh` optionally runs the Icarus SPI integration test. It requires Track 2's `hw/xip/build/crypto_xip.bin`, flash model and RTL. Set `TRACK2_HW` to the other worktree's `hw` directory to test before integration.

For the five-pin board build use `uplc_cek_bx_top`, `uplc_cek_engine.v`, the BX shell and dependencies, `hw/bx/pins.pcf`, and the real `hw/crypto/{sha256,blake2b}_core.v`. Omit the simulation directory. The engine instantiates the enabled cores. For an engine-only Yosys build use `read_verilog -defer` with the standalone wrapper or set the hash parameters to zero before hierarchy elaboration.

## Fixed control store

The synthesizable Verilog-2005 engine sequences a synchronous control ROM, a shared 16-bit arithmetic datapath, a register file, a micro-return stack and byte-addressable dual-lane RAM. The host writes only the UIMG and argument regions. Calls, branches and dispatch indices select states in the immutable control graph. The design has no RISC-V execution path for UPLC. Only the optional external crypto coprocessor can execute firmware.

`cek.hex` is the checked-in ROM initialization input to both Verilator and synthesis. After editing a `.uc` file run `timeout 180 nix develop -c python3 -B hw/cek/assemble.py` and commit the corresponding ROM changes. The assembler resolves state labels and writes a debug map under `hw/cek/build/`. Each state takes four clocks. The assembler encodes `lit` as two words except for the six limb buffer addresses available through constant input ports 16 through 21. In the control source, semicolons separate states and `#` starts a comment.

- `cek.uc` validates sections and references, constructs typed outer applications, and implements compute and return. Compound constants must follow their children in the image. Validation uses one byte per node in the result bank to check constant types, including both members of Data map pairs. String constants use kind 13, lambdas 14 and delays 15. Nil and cons store the UIMG element tag in their scalar slot. Each synthetic application counts the same steps as an Apply with a Const operand. Failed evaluations count the transitions actually performed. The golden manifest records zero as a placeholder on errors.
- `arena.uc` allocates immutable variable-length objects. Every edge points to an older object. On allocation pressure a backward scan marks the transitive closure of the register, micro-stack and continuation roots. Forwarding addresses allow a second scan to rewrite edges before sliding the live objects together. A failed retry reports OOM. Heap peaks count allocated records since the last collection plus survivors. Stack peaks count CEK frames.
- `builtins.uc` implements forces, partial applications, control, pairs, lists, bytes, hash streaming and XIP mailbox transfers. Unsupported IDs fail at the Builtin term with the tag in the result. The five-pin build disables XIP. The optional mailbox accepts up to 1,023 bytes. Large PQ signatures need the separate shell streaming path.
- `integer.uc` streams up to sixteen little-endian 32-bit limbs in two 16-bit halves with a guard word. It uses signed two's-complement storage, shift/add multiplication, restoring division and explicit floor correction. A result outside signed 512 bits exhausts the arithmetic workspace. Wide results use minimal signed little-endian bytes.
- `data.uc` implements Data constructors, destructors, structural equality and two-pass CBOR output. Nonempty lists and constructor fields use indefinite arrays. Empty arrays use `80`. Maps use definite lengths. Byte strings longer than 64 bytes use indefinite encoding with chunks of up to 64 bytes.

## Capacity

| Byte range | Use |
|---|---|
| 0 through 5119 | Contiguous UIMG from offset zero, then the compacting heap at the next even address. The maximum image is 4,624 bytes. |
| 5120 through 5631 | CMD_EXEC arguments |
| 5632 through 6143 | Limb buffers and synchronous result storage |
| 6144 through 7167 | Up to 85 twelve-byte continuation frames |

The engine uses 14 data EBRs, eight control EBRs, one register bank and one micro-stack bank. The micro-stack holds up to 255 saved words. The integrated board uses the remaining eight EBRs for the two hash cores (six) and the shell (two). The result byte limit is 256, independent of internal ByteString lengths. Return status 4 signals an exhausted bounded store. Execution time depends on operand sizes, collection, and the selected hash or XIP implementation.

## Verification on LP8K-CM81

The standalone check uses `synth_ice40 -nocarry` for both the isolated engine and the pin fixture. With carry packing enabled, icetime reported a loop through `$PACKER_VCC_NET` on the routed fixture. The LUT mapping passes both timing tools without ignoring loops or excluding paths.

| Measurement | Result |
|---|---:|
| Engine with hashes and XIP disabled | 1,189 LUT4s, 24 EBRs, 0 latches |
| Engine plus serial pin fixture | 1,248 LUT4s, 24 EBRs |
| nextpnr, seed 1, routed fixture | 35.16 MHz |
| icetime, routed fixture | 33.32 MHz |

With the BX streaming interface from `b8fe5e7`, `make synth-cek` mapped
`uplc_cek_bx_top` to 4,996 LUT4s and 32 EBRs. The 2,039-word ROM used
eight EBRs. The routed design occupied 7,197 of 7,680 logic cells and
reached 33.95 MHz on the core clock and 53.40 MHz on USB.
