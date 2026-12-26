# `uplc-fpga` — Senior hardware and compiler review

**Verdict: NO-GO for physical hardware qualification and Plutus semantic conformance.**

| Review item | Result |
|---|---|
| Repository | `/tmp/uplc-fpga-astra-review` |
| Reviewed commit | `2b4d629337edc385de00050b60e1033304efbb31` |
| Target | TinyFPGA BX · Lattice iCE40LP8K-CM81 |
| Review mode | Read-only HARDEN |
| Working tree | Clean before and after review |
| Independent reviewers | Four subsystem subagents, with coordinator verification |

The runtime permitted three concurrent subagents alongside the coordinator. I reviewed the compiler concurrently and started its independent reviewer when the first slot became available. All four subsystem reviews completed.

## 1. Executive summary

| Severity | Findings | Principal risks |
|---|---:|---|
| **CRITICAL** | **2** | SPI flash unavailable after configuration, unusable board-level PQ streaming |
| **HIGH** | **9** | Incorrect UPLC results, USB packet rejection, incompatible generated hardware, false-positive synthesis success |
| **MEDIUM** | **9** | Resource exhaustion, malformed input handling, timing qualification, reference-model defects |
| **LOW** | **2** | Incomplete reference dispatch and RV32I instruction validation |
| **Total** | **22** | |

The architecture is technically promising. The integrated CEK design maps to exactly **32/32 EBRs**, its checked-in control ROM matches all **2,047** assembled words, and focused RTL known-answer tests passed for the requested hash boundary lengths.

Three problems dominate readiness.

1. The current XIP bitstream packaging enables flash deep power-down, while the SPI reader immediately issues ordinary reads.
2. The protocol framer prevents the very streaming transactions that PQ verification requires.
3. Both the CEK and generated RTL contain reproducible semantic discrepancies that can change program results.

I would fix these before investing further effort in placement optimization or extended firmware qualification.

### Evidence classification

- **RTL reproduced** — exercised the checked-in RTL using an in-memory Yosys simulation.
- **Oracle reproduced** — exercised the Python reference evaluator or an in-memory CEK microinstruction interpreter.
- **Source verified** — established through the actual control flow, representation, or interface contract.
- **Hardware pending** — physical behavior still requires a board or routed timing report.

No files were modified.

---

# 2. Detailed findings

## CRITICAL

### F-01 — CRITICAL — XIP flash can remain asleep after FPGA configuration

**Subsystem:** SPI flash, board packaging, RV32I boot

**Locations**

- `Makefile:42–49`
- `cli/uplc-bx/src/board.rs:138–142`
- `hw/xip/spi_flash_xip.v:16–35`
- `hw/xip/crypto_xip_coproc.v:28–33,60–67`
- `hw/xip/spi_flash_model.v:23–39`

**Root cause**

Both board packaging paths invoke `icepack` without `-s`. The installed IceStorm executable explicitly documents `-s` as disabling the final SPI deep-sleep command.

The iCE40 configuration controller can issue `0xB9` after reading its configuration. The XIP reader has no wake-up state. Its first transaction is:

```verilog
shift <= {8'h03,address};
```

An AT25SF081 in deep power-down requires release using `0xAB` before ordinary reads.

The important distinction is that the FPGA configuration controller can put the flash back to sleep after the bootloader has transferred control. A programmer waking the flash earlier does not establish its state when user logic starts.

This behavior is documented by [Lattice's iCE40 programming specification](https://www.latticesemi.com/api/document/download?id=46502#page=22), [IceStorm's icepack implementation](https://github.com/YosysHQ/icestorm/blob/master/icepack/icepack.cc), and the [AT25SF081 datasheet](https://www.renesas.com/en/document/dst/at25sf081-datasheet?language=en#page=30).

**Reproduction**

1. Produce `uplc-pq-xip-bx.bin` using the current Makefile.
2. Program the firmware at `0x50000`.
3. Boot the user bitstream and issue a firmware-backed operation.
4. Observe the first SPI transaction.

The reader sends `03 05 00 00` without a preceding release command. A sleeping flash cannot supply the first instruction.

The simulation model starts permanently awake, concealing this integration failure.

**Recommended fix**

- Use `icepack -s` for every XIP-capable image.
- Add a power-up SPI initialization FSM that sends `0xAB`, deasserts CS, waits the datasheet recovery interval, then permits instruction fetches.
- Extend the flash model with awake/asleep states and command recovery timing.
- Verify cold boot and warm boot using a logic analyzer.

**Evidence:** Source verified against the installed tool and device documentation. Physical confirmation pending.

---

### F-02 — CRITICAL — `CMD_STREAM` cannot feed an executing PQ verifier

**Subsystem:** Protocol framer, XIP integration, host CLI

**Locations**

- `hw/bx/proto_framer.v:78–90,98–107,152,192–215,224–234`
- `hw/bx/bx_shell_core.v:43–46,105–108`
- `hw/bx/bx_shell.v:39–42,148–151`
- `hw/xip/pq_xip_bx_top.v:52–53,69–70`
- `hw/xip/crypto_xip_coproc.v:106–115,137–145`
- `hw/xip/README.md:35–48`
- `cli/uplc-bx/src/main.rs:157–168`
- `cli/uplc-bx/src/transport.rs:121–147`

**Root cause**

The framer rejects all non-reset commands while execution is active.

```verilog
end else if (was_busy || occupied) reject(BUSY);
```

The `STREAM` dispatch case appears after that rejection.

Three additional defects prevent a straightforward one-line repair.

- Replay advances every cycle without considering `stream_ready`.
- The board top leaves `.stream_ready()` disconnected.
- `.stream_last(stream_flags[1])` asserts `last` on every byte in a FINAL chunk.

The coprocessor accepts a byte only during a firmware read from MMIO port 2. It records EOF on the first accepted byte with `stream_last` asserted.

The CLI also sends EXEC and waits synchronously for RESULT, without implementing the required interleaved exchange.

**Reproduction**

An RTL simulation issued EXEC for builtin 224, held the engine busy, then sent a three-byte STREAM frame.

Actual response:

```text
55 50 ff 01 00 04 d7 b8
```

This is `RSP_ERROR(ERR_BUSY)`. No stream bytes were delivered.

The idle control acknowledged all three bytes without checking consumption.

```text
55 50 80 04 00 00 00 03 00 c5 09
```

The firmware expects stream records between 1,563 and 38,579 bytes according to `fw/crypto_xip/pq.md:15–21`.

**Impact**

All five board-level PQ verification operations are unusable through the documented protocol. Sending the record before execution loses it. Sending it during execution returns BUSY.

**Recommended fix**

Implement a genuine streaming transaction across the complete interface.

```text
Host              Framer              PQ engine
 EXEC ───────────► start ────────────► running
 STREAM(seq=0) ──► valid/data ───────►
                   ◄──────────── ready
 ACK ◄──────────── accepted chunk
 ...
 STREAM(FINAL) ──► final accepted byte
 RESULT ◄───────── done ◄──────────── firmware
```

- Permit matching STREAM frames during an active streaming execution.
- Validate builtin ID, sequence, FIRST and FINAL.
- Propagate `ready` through every shell layer.
- Advance the replay RAM and byte counter only on acceptance.
- Assert `last` exclusively for the final byte of the complete record.
- Define zero-length FINAL behavior.
- Handle early verifier completion and RESET without deadlocking replay.
- Split CLI execution submission, stream delivery and result reception.

`hw/xip/shell_test.v:13–23` currently ties streaming inputs off, so its integration test cannot detect this defect.

**Evidence:** RTL reproduced.

---

## HIGH

### F-03 — HIGH — USB receiver rejects legal Full-Speed EOP variation

**Locations:** `hw/bx/usb_fs_rx.v:55–78`, `hw/bx/usb_fs_pe.v:30–34`, `hw/bx/sim/sim_usb_phy_tb.cpp:91–100`

**Root cause:** Reception requires exactly two centered SE0 samples and byte alignment at EOP. Additional terminal symbol time can enter the NRZI, stuffing and CRC logic as data.

The USB specification permits shorter received SE0 intervals and defined end-of-packet dribble. See [USB 2.0 §§7.1.9.1 and 7.1.13.2.1](https://sinelab.net/pdf/usb-20-specification.pdf#page=185).

**Reproduction:** In-memory RTL simulation of the same valid OUT token, address 5, endpoint 2.

| Input waveform | `good` | `token_crc_ok` |
|---|---:|---:|
| Nominal eight-clock SE0 | 1 | 1 |
| Six-clock SE0, 125 ns | 0 | 1 |
| Final symbol extended three clocks, then nominal SE0 | 0 | 0 |

**Impact:** A compliant host or hub can produce packets that the receiver drops. Enumeration and bulk transfers can consequently depend on physical topology.

**Fix:** Qualify SE0 using the oversampling clock and the permitted width range. Preserve the last complete byte's CRC state through legal dribble. Add phase, EOP-width and terminal stuffing sweeps while retaining rejection of genuinely malformed packets.

**Evidence:** RTL reproduced.

---

### F-04 — HIGH — Loop initialization silently truncates ByteStrings and can change a validator Boolean

**Locations:** `compiler/uplc2rtl/src/lower.rs:77–84,154–160,399–408,458–465`, `compiler/uplc2rtl/src/rtl.rs:301–311,326–329,465–466`

**Root cause:** `Circuit::require` accepts any two ByteString capacities as compatible. Loop initialization does not enforce identical capacities, although recursive updates do.

The generated RTL assigns the entire length register while allowing Verilog to truncate data during a narrower assignment.

**Reproduction**

Using the accepted Z combinator from `examples/fib_fn.uplc:13`, compile this equivalent expression:

```text
λx. Z (λself. λr.
    if equalsByteString r (33 zero bytes)
    then equalsInteger (lengthOfByteString x) 33
    else False
) x
```

Apply it to `01` followed by 32 zero bytes.

- The captured parameter gets capacity 128.
- The loop register gets capacity 32.
- Initialization discards the leading `01` but retains length 33.
- Equality zero-extends the truncated register.

The Python CEK returned **False in 61 steps**. The generated assignment and comparison produce **True**.

**Fix:** Unify ByteString capacities across initializers, register uses and backedges before emission. Reject an incompatible initialization if widening is unavailable. Assert that each signal's runtime length remains within its physical capacity.

**Evidence:** Oracle reproduced and generated RTL source traced.

---

### F-05 — HIGH — UIMG erases runtime types and permits invalid builtin applications

**Locations:** `cli/uplc-bx/src/uimg.rs:124–128,151–156`, `tests/golden/ref_cek.py:1002–1008`, `hw/cek/cek.uc:123–131,139`, `hw/cek/builtins.uc:54–55,64,70–74,83–86`

**Root cause**

String and ByteString constants use the same UIMG representation. List serialization also discards the element type.

```rust
Constant::Bytes(b) => 0x4100_0000 | self.blob(b)?,
Constant::String(s) => 0x4100_0000 | self.blob(s.as_bytes())?,
```

The CEK therefore cannot distinguish these values. `trace` directly selects its second argument, while `mkCons` checks list shape without validating element compatibility.

**Reproduction**

```lisp
(program 1.1.0
  [(builtin lengthOfByteString) (con string "A")])
```

Compare with `(con bytestring #41)`.

Both produce the identical image:

```text
55494d470100020003000000000001000d000070001000410010003041
```

The reference evaluator rejects the string application. The actual CEK RTL returns integer `1`.

**Impact:** An invalid UPLC application can succeed. Similar type erasure affects polymorphic lists and trace arguments.

**Fix:** Preserve String and list-element types through a versioned image representation and runtime value tags. Until that representation exists, reject unsupported constants and applications during image generation.

**Evidence:** Oracle and RTL reproduced.

---

### F-06 — HIGH — `serialiseData` produces different bytes from Plutus

**Locations:** `hw/cek/data.uc:47–62,71–79`, `tests/golden/ref_cek.py:659–669`, `hw/cek/sim/vectors.py:206–212`

**Root cause:** Ordinary Data lists receive definite-length array headers. Long Data ByteStrings receive a single definite-length byte header. The local Python oracle repeats both choices.

Plutus serialization uses indefinite lists for nonempty Data lists and chunks ByteStrings longer than 64 bytes. See [Plutus Core specification, Appendix B](https://plutus.cardano.intersectmbo.org/resources/plutus-core-spec.pdf#page=68) and the [Plutus Data implementation](https://plutus.cardano.intersectmbo.org/haddock/latest/plutus-core/src/PlutusCore.Data.html).

| Input | Current encoding | Required encoding |
|---|---|---|
| `List [I 4]` | `81 04` | `9f 04 ff` |
| 65-byte `B` | `58 41 …` | `5f 58 40 … 41 … ff` |

**Reproduction:** The checked-in CEK ROM running in RTL simulation returned exactly `81 04` for the first case. The Python oracle returned the same incorrect bytes.

**Impact:** Contracts hashing serialized Data can produce different digests and different validation results.

**Fix:** Reuse the constructor-field list encoding for nonempty lists. Implement 64-byte chunk generation in both serialization passes. Correct the Python oracle and add independent byte-for-byte Plutus goldens.

**Evidence:** RTL and oracle reproduced.

---

### F-07 — HIGH — Generated PQ hardware advertises an unavailable streaming interface

**Locations:** `compiler/uplc2rtl/src/lower.rs:418–425`, `compiler/uplc2rtl/src/devices.rs:175–205`, `compiler/uplc2rtl/src/rtl/xip.v:13–21,34–36`, `compiler/uplc2rtl/src/shell.rs:87–91,112–120`, `fw/crypto_xip/pq.c:11–18,102–106,487–495`

**Root cause:** `--enable-xip` accepts all five PQ tags, generates length-prefixed mailbox operands and advertises PQ capabilities. The generated coprocessor instance omits its streaming inputs, and the generated board wrapper discards the shell stream.

Firmware instead requires a raw message in the mailbox and a separately delivered record.

**Reproduction:** Compile an application of `verifySlhDsaSha2_128s` with three empty ByteString operands and `--enable-xip`. Compilation succeeds. The firmware reaches its first blocking stream read with no connected producer.

**Impact:** Generated engines cannot execute the advertised operations, even after repairing F-02.

**Fix:** Reject tags 224–228 at compile time until generated cores implement the firmware's complete streaming ABI. Remove their capability bit in the interim.

Replace the string-presence checks at `compiler/uplc2rtl/tests/compiler.rs:88–119` with an actual transaction-level test.

**Evidence:** Source verified.

---

### F-08 — HIGH — Generated BLS pairing interface cannot represent firmware results

**Locations:** `compiler/uplc2rtl/src/lower.rs:474–476`, `compiler/uplc2rtl/src/devices.rs:175–181,219–232`, `compiler/uplc2rtl/src/rtl/xip.v:34–45`, `fw/crypto_xip/bls.c:143–151,186–201`, `hw/xip/README.md:55–59`

**Root cause:** The compiler assigns 256-byte result types to `millerLoop` and `mulMlResult`. Firmware returns a 576-byte Fp12 serialization.

The response logic explicitly rejects outputs exceeding the compiler's expected length.

For `mulMlResult` and `finalVerify`, firmware requires 1,023 mailbox bytes plus 133 stream bytes. The generated interface cannot supply that transaction.

**Reproduction:** Invoke builtin 68 with valid compressed G1 and G2 operands. Successful firmware execution returns length 576. The generated bridge converts it to status 1.

**Impact:** A valid pairing computation fails before a consuming operation can use its result.

**Fix:** Reject tags 68–70 during specialization until an internal 576-byte Miller-result representation and continuation transport exist. Keep the documented direct-coprocessor ABI separate from the 256-byte shell result limit.

**Evidence:** Source verified.

---

### F-09 — HIGH — Compiler infers argument types its own hardware cannot decode

**Locations:** `compiler/uplc2rtl/src/lower.rs:77–84,328–341`, `compiler/uplc2rtl/src/rtl.rs:90–94,117–152,157–164`, `docs/PROTOCOL.md:81–92`

**Root cause:** Mux type inference can assign a leading lambda parameter the type and capacity of its peer literal. The generated decoder supports only a narrower set of representations.

**Reproduction**

```lisp
(program 1.0.0
  (lam b (lam x
    [(force (builtin ifThenElse))
      b x (con integer 9223372036854775808)])))
```

The inferred arguments are `(Bool, BigInt)`. The wire protocol accepts no BigInt argument tag, and the generated decoder has no BigInt payload state.

Two related examples expose ByteString failures.

| Peer literal | Generated defect |
|---|---|
| `#ff` | `ty.bits() - 9` evaluates to `8 - 9`, causing debug overflow or an invalid wrapped slice |
| 256-byte literal | Eight-bit `left` and mandatory zero high-length byte reject the advertised maximum |

**Fix:** Validate all inferred parameter types against wire encodability before RTL generation. Introduce explicit widening for Int64 inputs where appropriate. Special-case single-byte shifts and decode lengths using at least nine bits.

**Evidence:** Source verified.

---

### F-10 — HIGH — `make synth-rtl` reports success after failed synthesis

**Location:** `Makefile:53–65`

**Root cause:** The multi-design shell loop has no fail-fast handling. Compiler, Yosys, nextpnr and icepack failures are followed by another command. The final `grep | tail` can return success even when no matching timing report exists.

**Reproduction:** I expanded the actual recipe with `make -n synth-rtl` and executed its control structure in memory with every compiler, synthesis, routing, packing and report command mocked to fail.

```text
Mocked failed compiles, synth, route, pack, report, recipe exit: 0
```

**Impact:** CI can report successful synthesis while bitstreams are missing or stale.

**Fix:** Add `set -euo pipefail` to the recipe and use explicit error handling for each stage. Build into fresh per-design output locations and publish a bitstream only after successful checks.

**Evidence:** Reproduced with the actual expanded recipe and controlled failing commands.

---

### F-11 — HIGH — ECDSA returns evaluation failure for a well-formed invalid signature

**Locations:** `fw/crypto_xip/verify.c:79–92`, `fw/crypto_xip/main.c:44–57`, `fw/crypto_xip/tests/classical.py:125–130`

**Root cause:** Firmware groups zero-valued compact signature components with malformed out-of-range encodings and returns `-1` for both.

Plutus distinguishes malformed inputs from a well-formed signature which fails verification. The compact encoding range includes zero. See [Plutus Core specification §4.3.3.1](https://plutus.cardano.intersectmbo.org/resources/plutus-core-spec.pdf#page=41) and [CIP-49](https://cips.cardano.org/cip/CIP-49).

**Reproduction:** Use the valid key and digest already loaded by `classical.py:125`, with its existing 64-zero-byte signature test.

| Result | Current | Required |
|---|---|---|
| Status | `STATUS_ERR_EVAL` | `STATUS_OK` |
| Value | None | Boolean False |

The current regression expects the incorrect outcome.

**Fix:** Use the established reference verifier's distinction between malformed encoding and failed verification. Preserve the existing high-S rejection behavior. Correct the regression to check both the status and Boolean result.

**Impact:** A contract that branches on signature failure instead terminates with an evaluation error.

**Evidence:** Source and reference-contract verified. Firmware execution pending.

---

## MEDIUM

### F-12 — MEDIUM — Unequal `equalsData` calls leak micro-return stack entries

**Locations:** `hw/cek/data.uc:31–43`, `hw/cek/builtins.uc:79–81`, `hw/cek/uplc_cek_engine.v:64–76,157,307–308`

**Root cause:** `equalNode` is called recursively. Mismatch branches jump directly to `false` instead of unwinding calls and saved tails.

```text
cmpPair → push tail A → push tail B → call equalNode
                                           ↓
                                    mismatch → false
```

**Reproduction:** Repeatedly evaluate unequal nested Data lists within one execution. A 64-application case comparing `[I 1]` against `[I 2]` exhausted the micro-stack in the interpreter. The otherwise identical equal-value control completed.

A single mismatch in that example leaves four stack words, including two tagged roots.

**Impact:** Valid terminating programs can return OOM. Retained roots can also increase GC pressure.

**Fix:** Return a Boolean through every recursive comparison. Restore both saved tails and unwind every call before returning the final Boolean.

**Evidence:** Microinstruction interpreter reproduced.

---

### F-13 — MEDIUM — Malformed compound UIMG constants pass validation

**Locations:** `hw/cek/cek.uc:19–47,122–133`, `docs/PROTOCOL.md:184–192`

**Root cause:** The validation pass checks node-reference bounds without enforcing compound child kinds. Materialization verifies that a child is a constant but does not validate its required structural role.

**Reproduction:** Load a valid-header UIMG with root 0, two nodes and empty pools.

```text
node[0] = 0x4a000001    CK_DATA_LIST → node 1
node[1] = 0x42000000    CK_UNIT
```

Actual RTL result is `STATUS_OK / VAL_OPAQUE`. A Data list requires an elements-list constant.

**Fix:** Validate compound constant shapes, list tails, Data field lists and map pair structure before materialization. Return `STATUS_ERR_BAD_PROG` for malformed images.

**Evidence:** RTL and microinstruction interpreter reproduced.

---

### F-14 — MEDIUM — Truncated oversized frames suppress subsequent commands indefinitely

**Locations:** `hw/bx/proto_framer.v:131–145,160–168,196–198`, `hw/bx/sim/sim_shell_tb.cpp:385–396`

**Root cause:** Oversized frames enter a discard state that consumes the complete declared payload plus CRC. There is no expiration for a sender that stops transmitting.

**Reproduction**

Send only:

```text
55 50 01 01 02
```

This declares a 513-byte PING. The FPGA returns `ERR_BAD_LEN`. After roughly 1,000 idle clocks, a valid RESET is silently consumed as part of the missing 515-byte tail.

The existing test deliberately supplies the full tail and therefore misses this recovery case.

**Fix:** Define an inter-byte idle timeout for incomplete and discarded frames. Resume magic detection after expiration while continuing to ignore embedded magic during contiguous malformed-frame draining.

**Evidence:** RTL reproduced.

---

### F-15 — MEDIUM — Compiler changes do not invalidate the release compiler used by synthesis

**Locations:** `Makefile:5,27–29,53–59`

**Root cause:** `$(UPLC2RTL)` is a file target without prerequisites. Make considers an existing release executable current regardless of edits to Rust sources, included Verilog templates or Cargo metadata.

**Reproduction:** Build once, edit `compiler/uplc2rtl/src/rtl.rs`, then invoke `make synth-rtl`. Make can reuse the previous compiler binary.

**Impact:** The resulting bitstream can represent an earlier compiler implementation.

**Fix:** Use a phony compiler-build prerequisite and let Cargo perform incremental freshness checks. Alternatively declare all source, template and manifest prerequisites explicitly.

**Evidence:** Source verified.

---

### F-16 — MEDIUM — Timing qualification permits a below-target IceTime estimate

**Locations:** `cli/uplc-bx/src/board.rs:77,105–124,138–162`, `Makefile:55–64`, `compiler/uplc2rtl/tests/synth.sh:6–20`, `hw/xip/constant_lut.py:1–27`

**Root cause:** The host synthesis path forces `-nocarry`, writes the bitstream before evaluating IceTime, and emits only a warning when its estimate misses the target.

The Makefile uses carry mapping with the constant-LUT hook but performs no IceTime check for the integrated bitstreams.

The compiler's 48 MHz Fibonacci qualification uses a separate probe and a dedicated constant-high cell. It excludes the USB shell.

**Reproduction:** With the supplied 15.50 MHz estimate and a 16 MHz target:

| Metric | Value |
|---|---:|
| Required period | 62.500 ns |
| Estimated period | 64.516 ns |
| Period deficit | 2.016 ns |
| Frequency deficit | 3.125% |

The CLI prints a warning and returns success.

**Carry-packing diagnosis:** `compiler/uplc2rtl/tests/tie_high.py:1–6` and `hw/xip/constant_lut.py:1–27` identify the specific nextpnr 0.8 packing issue. A spare LUT associated with a carry cell supplies a constant consumed by that same physical cell. IceTime sees a self-edge. The dedicated-LUT workaround removes this connection.

`-nocarry` avoids inferred carry-chain packing but changes the arithmetic implementation. The supplied 15.50 MHz result cannot be attributed specifically to the Fibonacci adder without its routed critical-path report.

**Fix:** Standardize the board build mapping and timing policy. Require explicit per-domain nextpnr checks and a reviewed IceTime result before declaring qualification. Preserve a dedicated constant LUT where necessary. Investigate registered or segmented arithmetic only after measuring the actual limiting path.

**Evidence:** Build behavior source verified. The supplied 15.50 MHz measurement was not independently reproduced.

---

### F-17 — MEDIUM — Z-combinator recognition reverses strict error evaluation order

**Locations:** `compiler/uplc2rtl/src/lower.rs:350–367,387–396`, `compiler/uplc2rtl/src/rtl.rs:473–475`

**Root cause:** `loop_call` evaluates initial operands before evaluating the functional argument to Z. Encountering `Value::Dead` exits immediately.

**Reproduction:** Using the recognized Z combinator:

```text
[Z
  [(lam unused (lam self (lam k k)))
    [(builtin divideInteger) (con integer 1) (con integer 0)]]
  (error)]
```

The reference evaluator reports division by zero. The compiler reaches the later explicit error first and emits generic evaluation failure.

**Impact:** Observable status changes from `STATUS_ERR_DIV_ZERO` to `STATUS_ERR_EVAL`.

**Fix:** Evaluate the functional first under normal call-by-value ordering, or require it to be a syntactic lambda before evaluating the loop's initial operands.

**Evidence:** Oracle reproduced and compiler source traced.

---

### F-18 — MEDIUM — Flat Data decoder accepts invalid Plutus CBOR byte chunks

**Locations:** `compiler/uplc2rtl/src/data.rs:64–75,92–102`, `compiler/uplc2rtl/src/flat.rs:153–158`

**Root cause:** The decoder accepts any definite ByteString length and any definite chunk size within an indefinite ByteString. Plutus Data decoding restricts individual encoded byte chunks to 64 bytes, including the ByteStrings used for large integers.

See [Plutus Core specification, Appendix B](https://plutus.cardano.intersectmbo.org/resources/plutus-core-spec.pdf#page=68).

**Reproduction:** Supply a Flat Data constant whose embedded CBOR starts with `58 41` followed by 65 bytes. The Rust decoder consumes all 65 bytes as a single definite string.

**Impact:** The frontend accepts programs outside the supported Plutus serialization contract.

**Fix:** Reject definite chunks exceeding 64 bytes in both paths. Keep support for valid indefinite sequences whose individual chunks satisfy that limit. Add 64/65-byte positive and negative tests.

**Evidence:** Source and reference-contract verified.

---

### F-19 — MEDIUM — XIP board advertises SHA-256 without implementing its dispatch

**Locations:** `hw/xip/pq_xip_bx_top.v:28–38`, `fw/crypto_xip/main.c:33–53`, `hw/xip/pq_xip_engine.v:99–104`, `docs/PROTOCOL.md:73`

**Root cause:** `XIP_CAPS = 0x071A` sets `CAP_SHA2_256`. Firmware dispatch handles SHA3, Keccak and RIPEMD-160, alongside signature and group operations, but lacks builtin 18.

**Reproduction:** Read INFO and then issue `EXEC(18, #616263)`. Firmware returns status 6 with builtin ID 18.

**Fix:** Route ID 18 through the existing hardware SHA-256 MMIO interface or clear the advertised capability. Add a test that exercises every advertised operation through the fixed board engine.

**Evidence:** Source verified.

---

### F-20 — MEDIUM — Golden generation can claim external verification that never occurred

**Locations:** `tests/golden/ref_cek.py:1527–1553,1586–1619,1774–1776`, `Makefile:19–21`

**Root cause:** The external evaluator is selected through a developer-specific absolute path:

```python
Path("/Users/angerman/Projects/zw3rk/uplcrane/target/release/uplcrane")
```

Missing executables cause a silent return. The final message unconditionally claims all programs were cross-checked. Parameterized contracts are skipped by the closed-program verification loop.

**Reproduction:** Run golden generation on a machine without that absolute path. The external comparison is skipped while the completion message still claims verification.

The path exists on the reviewed machine, but it is not supplied by `flake.nix`.

**Fix:** Resolve the evaluator through an explicit configuration variable or pinned development dependency. Distinguish verified, skipped and failed cases. Make an explicitly requested independent verification run fail if its evaluator is missing.

**Evidence:** Source verified.

---

## LOW

### F-21 — LOW — Standalone reference evaluator crashes on Map builtins

**Locations:** `tests/golden/ref_cek.py:148–161,1312–1327,1444–1446`, `hw/cek/sim/vectors.py:213–214`

**Root cause:** `mapData` and `unMapData` have implementations but are missing from `BUILTIN_SIG`. The CEK vector generator patches the dictionary at runtime.

**Reproduction**

```lisp
(program 1.1.0
  [(builtin mapData)
    [(builtin mkNilPairData) (con unit ())]])
```

Standalone reference execution produced:

```text
KeyError 'mapData'
```

Adding the existing vector-generator signature entries in memory produced the expected empty Data map in ten steps.

**Fix:** Declare both `(0, 1)` signatures in the shared reference evaluator and remove the test-local mutation.

**Evidence:** Oracle reproduced.

---

### F-22 — LOW — RV32I silently retires unsupported MISC-MEM encodings

**Location:** `hw/xip/rv32i_xip_cpu.v:1–2,86–96`

**Root cause:** The decoder treats every opcode `0x0F` as FENCE without checking `funct3`.

**Reproduction:** Feed instruction `0x0000700F` at reset PC `0x50000`.

| Instruction | Observed RTL behavior |
|---|---|
| `0x0000000F` | Advances to `0x50004` |
| `0x0000700F` | Also advances to `0x50004` |
| `0xFFFFFFFF` | Traps |

The unsupported instruction contradicts the core's stated illegal-instruction policy. See the [RV32I instruction encodings](https://github.com/riscv/riscv-opcodes/blob/master/extensions/rv_i).

**Fix:** Accept the supported FENCE encoding explicitly. Route other unsupported MISC-MEM encodings to `FAULT`.

**Evidence:** RTL reproduced.

---

# 3. Cross-cutting verification

## 3.1 Resource utilization and control-store integrity

Independent Yosys memory-mapping passes produced the following results.

| Resource | CEK board top | PQ-XIP board top |
|---|---:|---:|
| Available EBRs | 32 | 32 |
| Mapped EBRs | **32** | **25** |
| Remaining EBRs | **0** | **7** |
| Structural `check -assert` problems | 0 | 0 |

### CEK EBR allocation

| Component | EBRs |
|---|---:|
| CEK control ROM | 8 |
| Heap, image, argument and scratch RAM | 14 |
| Register bank | 1 |
| Micro-return stack | 1 |
| SHA-256 | 2 |
| BLAKE2b | 4 |
| USB packet memory | 1 |
| Protocol receive buffer | 1 |
| **Total** | **32** |

The integrated allocation differs from the older standalone figures in `hw/cek/README.md:32–43`.

I independently reassembled the microcode in memory and compared it against `hw/cek/cek.hex`.

```text
CEK states: 2047
Branch targets valid: True
```

All 2,047 encoded words match. All statically encoded branch destinations resolve inside the ROM and avoid literal payload words.

The engine maintains a 12-bit PC and uses its lower 11 bits for ROM access at `hw/cek/uplc_cek_engine.v:47–49,295`. The current static branch targets fit. I found no demonstrated reachable address alias in the assembled program.

**Resource implication:** The CEK has one unused ROM word and zero spare EBRs. Correcting the microcode findings will require reclaiming control-store space, changing instruction density or revisiting the memory allocation.

## 3.2 Hash-core verification

I executed focused simulations using the actual RTL and independent Python `hashlib` expectations.

| Core | Tested message lengths | Outcome |
|---|---|---|
| SHA-256 | 0, 55, 56, 64 | PASS |
| BLAKE2b-224 | 0, 127, 128, 129 | PASS |
| BLAKE2b-256 | 0, 127, 128, 129 | PASS |
| SHA3-256 | 135, 136, 137 | PASS |
| SHAKE128, 32-byte output | 167, 168, 169 | PASS |

**18 focused known-answer cases passed.**

The SHA-256 and BLAKE2b cases ran consecutively without resetting between messages. The BLAKE2b tests alternated digest sizes, checking the 224-bit output alignment.

An intentionally incorrect SHA-256 expectation triggered the simulation assertion, confirming that the comparison was active.

These checks cover functional RTL. They do not establish routed timing or complete hardware equivalence.

## 3.3 Additional audit observations

The following areas received source inspection without a demonstrated defect sufficient for another finding.

| Area | Assessment |
|---|---|
| PLL parameters | The stated divider settings produce 48 MHz from 16 MHz. |
| USB pads | Explicit `SB_IO` tristate instances and lock-qualified pull-up are present. |
| Byte CDC | Request and acknowledgement synchronizers, held payload and an additional settling stage are present. Physical CDC margin remains unmeasured. |
| 48 MHz shared-clock mode | Both domains use the PLL clock. The CLI applies the additional clock constraint hook. |
| CRC-16/CCITT-FALSE | Polynomial, initialization, byte coverage and wire order agree with the documented protocol. |
| CEK arithmetic | Source implements separate floor and truncating operations with signed multiword arithmetic. Full regression pending. |
| CEK GC | Register, tagged micro-stack and continuation root traversal are present. F-12 demonstrates an independent root-retention defect. |
| Generated integer arithmetic | Checked Int64 overflow is explicitly documented in `compiler/uplc2rtl/README.md:33`. Dynamic promotion is unavailable. |
| RV32I | Signed comparisons, iterative arithmetic shifts, aligned load/store checks, `x0` write suppression and JALR bit-zero clearing are present. |
| Classical crypto | Ed25519 encoding checks, ECDSA low-S handling and BLS point/subgroup checks are present. Complete interoperability testing remains outstanding. |
| Firmware RAM | The linker reserves the first 1 KiB for the mailbox and establishes the stack at `0x2000`. |
| Host flashing | Bitstream size, sync-word validation and explicit `--yes` execution are present. |
| Host serial configuration | Platform-specific raw termios configuration is present. Actual macOS and Linux ACM operation remains unverified. |

### Important assurance limits

`fw/crypto_xip/tests/stack.py:16,48–61` calculates direct-call stack bounds for BLS and PQ. It excludes the classical verification and RIPEMD modules from its frame inventory. I found no demonstrated stack overflow, and I cannot certify the complete firmware stack bound from that script.

Likewise, the full PQ and classical firmware KAT suites were not executed. Their review establishes specific integration and interoperability defects, without constituting independent cryptographic qualification.

---

## 3.4 Commands and evidence

The review used installed Nix-store tools directly because the worktree and execution environment were read-only.

Relevant command forms and outcomes are summarized below. The simulation harnesses and assembler checks were supplied through standard input or in-memory Python, with no generated repository files.

| Command | Outcome |
|---|---|
| `git rev-parse HEAD` | `2b4d629337edc385de00050b60e1033304efbb31` |
| `git --no-optional-locks status --short --branch` | Clean detached HEAD |
| `timeout 5 icepack -h` | Confirmed the `-s` deep-sleep suppression option |
| `timeout 10 make -n synth-rtl` | Expanded current synthesis recipe |
| `timeout 10 python3 -B -c …` | ROM parity, static branch checks and Python oracle reproductions |
| `timeout 20 yosys -Q -T -s -` | USB PHY and protocol framer reproductions |
| `timeout 55 yosys -Q -T -s -` | CEK image, type-erasure and CBOR reproductions |
| `timeout 75 yosys -Q -T -s -` | SHA-256 and BLAKE2b boundary simulations |
| `timeout 140 yosys -Q -T -s -` | SHA3-256 and SHAKE128 boundary simulations |
| `verilator --lint-only --language 1364-2005 --top-module …` | Passed for the four crypto cores and `pq_xip_engine` |

The integrated memory checks used the corresponding source lists from `Makefile:7–10,34–35,44–46`, with these Yosys passes:

```sh
timeout 75 yosys -p "
  read_verilog $sources
  synth_ice40 -top uplc_cek_bx_top -run begin:map_gates
  stat
  check -assert
"
```

```sh
timeout 75 yosys -p "
  read_verilog $sources
  synth_ice40 -top pq_xip_bx_top -run begin:map_gates
  stat
  check -assert
"
```

Full synthesis encountered an ABC scratch-directory creation failure under the read-only environment. Consequently, the following remain unverified:

- Final integrated LUT and logic-cell utilization.
- Placement, routing and worst-path timing.
- The reported 15.50 MHz Fibonacci build.
- Full Cargo and Verilator regression suites.
- Firmware compilation, linked stack bounds and complete KAT execution.
- Physical board enumeration, programming and operation.

---

# 4. Hardware-readiness checklist

## P0 — Required before board-level qualification

- [ ] **F-01:** Package XIP bitstreams with flash sleep disabled and implement explicit flash wake-up.
- [ ] **F-02:** Complete the end-to-end STREAM ready/valid protocol.
- [ ] **F-03:** Correct USB EOP reception and dribble handling.
- [ ] **F-04–F-06:** Eliminate the demonstrated semantic discrepancies.
- [ ] **F-07–F-09:** Reject unsupported generated interfaces until they are physically implementable.
- [ ] **F-10:** Make synthesis failures propagate to the caller.
- [ ] **F-11:** Align ECDSA status behavior with Plutus.

## P1 — Physical TinyFPGA BX bring-up

| Check | Required observation |
|---|---|
| PLL startup | Stable 48 MHz USB clock before pull-up activation |
| USB attachment | D+ pull-up activates after lock, pads remain undriven when idle |
| macOS enumeration | Reliable `/dev/cu.usbmodem*` appearance and repeated open/close |
| Linux enumeration | Reliable `/dev/ttyACM*` appearance with CDC ACM binding |
| USB reset | Address, configuration, endpoint toggles and CDC mailboxes reset coherently |
| USB retransmission | Lost ACK, duplicate OUT, NAK and exact 64-byte transfers preserve payload |
| SPI boot | Wake-up, CS-high recovery interval and correct first read from `0x50000` |
| SPI transactions | Correct command/address order, sampled MISO and CS separation |
| Firmware reset | Repeatable execution after CMD_RESET and USB bus reset |
| PQ streaming | Full record acceptance under stalls, final-byte EOF and early termination |
| Flash protection | Verify board metadata and user-image boundaries before programming firmware |

## P1 — Timing closure

| Domain | Required frequency | Maximum period |
|---|---:|---:|
| USB | 48 MHz | 20.833 ns |
| Standard CEK/XIP core | 16 MHz | 62.500 ns |
| Optional shared-clock RTL core | 48 MHz | 20.833 ns |

For each integrated shipping design:

- [ ] Capture nextpnr's final routed timing JSON.
- [ ] Verify the surviving clock names and their actual constraints.
- [ ] Examine paths crossing USB and core domains separately.
- [ ] Run IceTime on the exact routed ASC used for packing.
- [ ] Remove any packed constant/carry self-connection using the existing dedicated-LUT technique.
- [ ] Compare carry-enabled and `-nocarry` mapping with identical constraints.
- [ ] Inspect the actual critical path before selecting an arithmetic redesign.
- [ ] Record placement seed, tool versions and achieved margins.

The standalone CEK fixture and compiler probe are useful engineering measurements. Neither establishes timing closure of the complete USB-connected board image.

## P2 — Integrated regression and semantic qualification

Run these in a writable checkout after the fixes.

```sh
timeout 3600 nix develop -c make test-bx
timeout 3600 nix develop -c make test-crypto
timeout 1800 nix develop -c make test-cek
timeout 1800 nix develop -c make test-uplc2rtl
timeout 1800 nix develop -c make test-cli

timeout 600 nix develop -c make fw-xip
timeout 900 nix develop -c make test-xip-smoke
timeout 86400 nix develop -c hw/xip/test_xip.sh

timeout 7200 nix develop -c make synth-all
```

Add independent regressions for:

- Repeated unequal nested Data comparisons under GC pressure.
- Nested and malformed UIMG compound constants.
- ByteString lengths 0, 1, 32, 33, 64, 65, 255 and 256.
- Z-combinator register-width preservation and strict evaluation order.
- All four signed division variants at Int64 and 512-bit boundaries.
- Firmware stack high-water marks across every dispatch family.
- Complete PQ records through the real protocol framer.
- CEK hashing with the actual SHA-256 and BLAKE2b cores, since `hw/cek/test_cek.sh:12–14` currently selects simulation hash models.
- Independent Plutus serialization and signature-result goldens.

---

# 5. Final assessment

| Subsystem | Readiness |
|---|---|
| USB PHY and CDC shell | **Blocked** by EOP compatibility and recovery defects |
| Protocol framer | **Blocked** by streaming architecture |
| Hardware CEK | **Blocked** by semantic discrepancies and micro-stack leakage |
| Standalone hash engines | Focused functional checks passed |
| RV32I XIP | **Blocked** by flash initialization |
| Classical and PQ firmware | Partial verification only |
| `uplc2rtl` | **Blocked** by silent ByteString truncation and incompatible device interfaces |
| Build and reproducibility | **Blocked** by false-success synthesis and stale compiler reuse |

**The highest-value next milestone is a fully integrated, physically bootable XIP board image that completes one real streamed verification through USB, alongside a CEK image that passes independent Plutus semantic goldens.**

The current design has credible hardware foundations, particularly its ROM density and EBR utilization. The remaining defects are consequential enough that successful isolated simulations cannot establish board readiness or validator correctness.