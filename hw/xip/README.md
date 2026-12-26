# TinyFPGA BX crypto XIP

From the repository root, run the checks with the development flake.

```sh
timeout 3600 nix develop -c hw/crypto/test_crypto.sh
timeout 900 nix develop -c hw/xip/test_xip.sh smoke
timeout 3600 nix develop -c hw/xip/place.sh rv32i_xip_cpu crypto_xip_coproc
timeout 86400 nix develop -c hw/xip/test_xip.sh
```

The smoke check builds the firmware, checks all linked stack frames and
runs the CPU, flash, engine and mailbox regressions. The engine test sends
FN-DSA-512 in chunks of up to 508 bytes, including a tampered signature,
an empty FINAL and an interrupted execution. To rerun just the native
signature checks and the two ECDSA mailbox boundary cases after smoke, use
`timeout 720 nix develop -c python3 fw/crypto_xip/tests/classical.py --rtl`.

The last command in the block runs every firmware vector through Verilator
before place and route. Use a decimal ID in place of `smoke` to select one
builtin. Large pairings involve long, cycle-by-cycle SPI simulations. Each
log line records
the cycles from the request edge through completion and the number of
stream bytes consumed. The instruction cache survives soft reset, so a
single-case cycle count can differ from one in a sequence. The two copies
of a signature test differ by one bit. For hash functions each distinct
input is compared to its own expected digest.

`timeout 600 nix develop -c fw/crypto_xip/build.sh` produces
`hw/xip/build/crypto_xip.bin` and the corresponding ELF. Keep the binary
at flash offset **0x50000**, above the user bitstream. The linker rejects
initialized writable data and limits the ROM to 700 KiB. The firmware uses
Clang RV32I/ILP32, LLD and llvm-objcopy. The build checks the SHA-256 of the
blst 0.3.16 crate, using the local Cargo cache if available. The preparation
script selects portable 32-bit arithmetic and fixed scratch bounds for the
single-pair code path. The verification-only Monocypher and micro-ecc
sources retain their upstream notices.

## Engine and stream

The section 5 signals on `pq_xip_engine` are accompanied by the SPI pins
and stream signals. Advertise a fixed engine with argument support and
no program load. Send a section 3.2 argument block consisting of an Int64
builtin ID (0..255) and a ByteString containing the section 7.4 mailbox
bytes. That leaves up to 498 payload bytes in a 512-byte command. Send
the large record separately through `stream_valid`, `stream_ready`,
`stream_byte[7:0]`, and `stream_last`. A transfer occurs on a rising
clock edge with both valid and ready high. Hold data and last stable
under backpressure. Last marks the end of the complete record, including
any replays. For an empty FINAL, pulse `stream_last` for one cycle with
`stream_valid` low while the engine is active. This records EOF even if
firmware is still computing. Keep `stream_last` low in all other idle cycles.
Abort any outstanding input on completion or reset.
The shell must supply this stream while the engine is busy. Frame decoding,
sequence numbers, CRC and acknowledgements belong to the shell.

[The PQ packing guide](../../fw/crypto_xip/pq.md) gives exact lengths and
the replay order. The message alone occupies the mailbox. The replay
check compares all 32 digest bytes before a row can contribute to acceptance.

For classical signature verification, send the three length-prefixed
arguments defined in section 7.4. G1 and G2 values use canonical compressed
48- and 96-byte encodings, including internally between operations. Supply
the signed 32-byte little-endian scalar first for scalar multiplication.
Hash-to-group takes message and DST. Each operand has a u16le length.
Miller results use blst's 576-byte big-endian Fp12 serialization. For IDs
69 and 70 put the first 1023 bytes of the two packed operands in the
mailbox, then stream the remaining 133 bytes. Use the direct coprocessor
for these calls and for 576-byte results. The shell limits output to 256
bytes and reports STATUS_ERR_OOM for larger values. Unsupported IDs return
status 6 and the engine reports the ID in res_val_i64.

## Memory and timing

RAM covers 0x0000..0x1fff. The first 1024 bytes form the mailbox. Firmware
stack grows down from 0x2000. The CPU uses one register-file read port,
iterative shifts and a 128-entry immutable instruction cache sharing the
register-file EBRs. Data reads from ROM and instruction misses issue 0x03
SPI reads. Reset restarts the CPU at 0x50000. Before servicing reads the
reader sends 0xAB and holds CS high for at least 128 clocks (8 µs at
16 MHz). The simulated flash starts asleep and accepts 0xB9 to return
to deep power-down. Reconfigure the FPGA if changing the flash image.
MMIO accesses are blocking aligned words at 0x10000000 plus four times
the following register index.

| Index | Access | Meaning |
|---|---|---|
| 0 | R | Input length in bits 25..16 and ID in bits 7..0 |
| 1 | W | Output length in bits 25..16, boolean in bit 8 and status in bits 7..0 |
| 2 | R | Stream byte, or 256 after last |
| 3..5 | W, W, R | SHA-256 length, input byte, next digest byte |
| 6..9 | W, W, W, R | Keccak mode, absorb byte, finalize, next squeeze byte |
| 10..13 | W, W, R, R | Unsigned multiplier operands, low word, high word |

The synthesis report counts each unwrapped module. The CPU check also
limits the combined CPU, SPI reader and serial fixture to 1,150 LUT4s.
The P&R fixture serializes stimulus and observation over the available
board pins to keep all ports live. Both variants include the SPI reader.
Use the fixture only for timing tests. Do not flash it as a USB application.

Both P&R runs use a pre-placement hook for nextpnr-ice40 0.8.
If the packer places its constant LUT on a carry cell fed by that same
constant, the hook separates them. Otherwise it changes nothing. This
avoids a physical self-connection flagged as a loop by icetime. Timing
checks use the original 16 MHz constraint and include IO paths.
