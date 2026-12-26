# `uplc-fpga` Host ↔ TinyFPGA BX Wire Protocol & Shared RTL Engine Contract

Version: `1`
Applies to: `hw/bx/` (USB-CDC shell), `hw/cek/` (`uplc-cek-bx`), `compiler/uplc2rtl/` (`uplc2rtl` generated bitstreams), and `cli/uplc-bx/` (host CLI).

---

## 1. Physical & Transport Layer

- **Hardware target:** TinyFPGA BX (`iCE40LP8K-CM81`), Full-Speed USB-CDC ACM (12 Mbps) via `USB_P` (`B4`), `USB_N` (`A4`), `USB_PU` (`A3`).
- **Host serial device:** `/dev/cu.usbmodem*` (macOS) / `/dev/ttyACM*` (Linux). Baud rate is ignored by USB-CDC ACM; host configures raw 8N1 mode (`115200` default for compatibility).
- **Simulation transport:** Verilator harnesses (`--sim`) speak the exact same framed byte stream over stdin/stdout (or a PTY), bypassing the raw USB PHY while exercising `proto_framer` and the exact RTL engine.

---

## 2. Binary Frame Format

Every frame in both directions (Host → FPGA and FPGA → Host) uses the same little-endian envelope:

| Byte Offset | Size | Field | Description |
|---:|---:|---|---|
| `0` | 1 | `MAGIC0` | `0x55` (`'U'`) |
| `1` | 1 | `MAGIC1` | `0x50` (`'P'`) |
| `2` | 1 | `TYPE` | Command code (`0x01..0x05`) or Response code (`0x80..0xFF`) |
| `3` | 2 | `LEN` | Little-endian `u16`, payload byte count (`0..=512`) |
| `5` | `LEN` | `PAYLOAD` | Command or response payload bytes |
| `5 + LEN` | 2 | `CRC16` | Little-endian `u16`, CRC-16/CCITT-FALSE over bytes `[2 .. 5 + LEN)` |

### CRC-16/CCITT-FALSE Specification
- Polynomial: `0x1021` (MSB-first, non-reflected)
- Initial value: `0xFFFF`
- Final XOR: `0x0000`
- Coverage: `[TYPE, LEN_LO, LEN_HI, PAYLOAD[0], ..., PAYLOAD[LEN-1]]` (excludes `MAGIC0`, `MAGIC1`, and `CRC16` itself).
- Check vector: CRC-16 over ASCII `"123456789"` (`0x31..0x39`) = `0x29B1`.

### Framing Rules
- Maximum payload length is **`512` bytes** (`LEN <= 512`). If `LEN > 512`, the FPGA drops the frame and replies with `RSP_ERROR(ERR_BAD_LEN)`.
- The FPGA verifies `CRC16` atomically in its 512-byte RX buffer before dispatching any command to the engine. On CRC mismatch, the FPGA replies with `RSP_ERROR(ERR_BAD_CRC)` and performs no state mutation.
- If a command arrives while the engine is busy executing (`exec_busy == 1`), `CMD_PING` and `CMD_INFO` may either wait or return `RSP_ERROR(ERR_BUSY)`; `CMD_LOAD` and `CMD_EXEC` return `RSP_ERROR(ERR_BUSY)`.

---

## 3. Commands (Host → FPGA)

| Code | Name | Request Payload | Response |
|---:|---|---|---|
| `0x01` | `CMD_PING` | `0..=64` arbitrary bytes | `RSP_PONG` (`0x81`) echoing the exact payload |
| `0x02` | `CMD_INFO` | Empty (`LEN = 0`) | `RSP_INFO` (`0x82`, 32-byte info struct) |
| `0x03` | `CMD_RESET` | Empty (`LEN = 0`) | `RSP_OK` (`0x80`, empty payload) |
| `0x04` | `CMD_LOAD` | `offset: u16le` (2B) + `chunk: [u8; N]` (`0 <= N <= 510`) | `RSP_OK` (`0x80`, 4B: `next_offset: u16le`, `loaded_len: u16le`) |
| `0x05` | `CMD_EXEC` | Optional typed argument block (0..=512 bytes; `LEN = 0` for 0 args) | `RSP_RESULT` (`0x85`, 28B header + `val_len` trailing bytes) |
| `0x06` | `CMD_STREAM` | `seq: u16le` (2B) + `flags: u8` (`bit0=FIRST`, `bit1=FINAL`) + `builtin_id: u8` + `chunk[0..508]` | `RSP_OK` (`0x80`, 4B: `ack_seq: u16le`, `rx_bytes: u16le`) — feeds large streaming PQ signatures (e.g. 7,856B SLH-DSA-SHA2-128s, 4,627B ML-DSA-87) directly to Phase 2 XIP coprocessor without needing an 8 KB RAM buffer! |

### 3.1 `RSP_INFO` (`0x82`) — 32 Bytes Fixed

| Offset | Size | Field | Description |
|---:|---:|---|---|
| `0` | 8 | `design_id` | ASCII, NUL-padded: `"CEK-BX\0\0"` or `"RTL-BX\0\0"` |
| `8` | 8 | `build_tag` | ASCII, space/NUL-padded tag, e.g. `"UPLC110 "` / `"FIB-Z1  "` / `"VESTING "` / `"ESCROW  "` |
| `16` | 1 | `proto_ver` | `1` |
| `17` | 1 | `clk_mhz` | Engine clock frequency in MHz (e.g. `16` or `48`) |
| `18` | 2 | `bram_kb` | Engine BRAM allocation in KB (`u16le`; e.g. `15` for CEK, `0` for zero-heap RTL) |
| `20` | 2 | `lut_est` | Build-time LUT4 estimate / build tag (`u16le`) |
| `22` | 2 | `max_prog_bytes` | Max `CMD_LOAD` program bytes (`u16le`; e.g. `4096` for CEK, `0` for fixed RTL) |
| `24` | 4 | `caps` | Capability bitmask (`u32le`, see below) |
| `28` | 4 | `reserved` | `0` |

**`caps` bitmask:**
- Bit `0` (`0x0001`): `CAP_LOADABLE` (supports `CMD_LOAD` program images)
- Bit `1` (`0x0002`): `CAP_ARGS` (accepts typed arguments in `CMD_EXEC`)
- Bit `2` (`0x0004`): `CAP_CONSTR_CASE` (UPLC 1.1.0 `Constr`/`Case`)
- Bit `3` (`0x0008`): `CAP_BYTESTRING` (ByteString operations & results)
- Bit `4` (`0x0010`): `CAP_SHA2_256` (folded hardware `sha2_256` builtin)
- Bit `5` (`0x0020`): `CAP_BLAKE2B` (folded hardware `blake2b_256` & `blake2b_224` builtins)
- Bit `6` (`0x0040`): `CAP_BIGINT` (multi-limb exact BigInt ALU, up to 256/512 bits)
- Bit `7` (`0x0080`): `CAP_PLUTUS_DATA` (full Plutus `Data` builtins incl. `serialiseData`)
- Bit `8` (`0x0100`): `CAP_CRYPTO_XIP` (Phase 2 on-chip RV32I SPI-Flash XIP crypto coprocessor at `0x50000+`)
- Bit `9` (`0x0200`): `CAP_KECCAK` (shared folded hardware `Keccak-f[1600]` engine: SHAKE128/256, `keccak_256`, `sha3_256`)
- Bit `10` (`0x0400`): `CAP_QUANTUM_DINGO_PQ` (on-chip QuantumDingo PQ verifiers: SLH-DSA-SHA2-128s, FN-DSA-512, ML-DSA-44/65/87)

### 3.2 `CMD_EXEC` (`0x05`) Typed Arguments Payload

- If `LEN == 0`: `argc = 0` (closed program evaluation).
- If `LEN >= 2`:
  - Byte `0`: `flags` (`0x00`)
  - Byte `1`: `argc` (`0..=16`)
  - Followed by `argc` sequentially encoded arguments:
    - `arg_type: u8`:
      - `0x01` (`ARG_INT64`): 8 bytes signed two's-complement `i64le`
      - `0x02` (`ARG_BOOL`): 1 byte (`0x00 = False`, `0x01 = True`)
      - `0x03` (`ARG_UNIT`): 0 bytes
      - `0x04` (`ARG_BYTESTRING`): `len: u16le` followed by `len` raw bytes

### 3.3 `RSP_RESULT` (`0x85`) — 28-Byte Header + Optional Value Bytes

| Offset | Size | Field | Description |
|---:|---:|---|---|
| `0` | 1 | `status` | Result status code (see table below) |
| `1` | 1 | `val_type` | Value type tag (see table below) |
| `2` | 2 | `val_len` | Byte length of trailing `val_bytes` (`0..=256`, only non-zero when `val_type == 0x04`) |
| `4` | 8 | `val_i64` | Signed `i64le` (integer value, `0/1` for bool, tag for `CONSTR`, `0` otherwise) |
| `12` | 8 | `cycles` | Exact 64-bit hardware clock cycle count (`u64le`) from `exec_start` to `exec_done` |
| `20` | 4 | `steps` | Machine steps (CEK transitions or RTL FSM iterations, `u32le`) |
| `24` | 2 | `peak_heap` | Peak heap/arena entries used (`u16le`; `0` for zero-heap `uplc2rtl`) |
| `26` | 2 | `peak_stack` | Peak kont/stack depth (`u16le`; `0` for zero-heap `uplc2rtl`) |
| `28` | `val_len` | `val_bytes` | Raw ByteString result bytes when `val_type == 0x04` |

**`status` codes:**
- `0x00` = `STATUS_OK`
- `0x01` = `STATUS_ERR_EVAL` (UPLC `(error)` / validator reject / OOB index / case mismatch)
- `0x02` = `STATUS_ERR_TYPE` (runtime type error or invalid builtin application)
- `0x03` = `STATUS_ERR_DIV_ZERO` (division/modulo by zero)
- `0x04` = `STATUS_ERR_OOM` (heap, env, stack, or bytestring scratchpad exhausted)
- `0x05` = `STATUS_ERR_BAD_PROG` (invalid magic/version/node reference in `UPLC-IMG`)
- `0x06` = `STATUS_ERR_UNSUPPORTED` (fail-closed: unsupported builtin or `CMD_LOAD` on fixed RTL; when caused by an unwired builtin, `val_i64` holds the offending Plutus FLAT builtin tag ID so host reports `UNSUPPORTED_BUILTIN(<id>)` — never fake crypto or call back to host!)
- `0x07` = `STATUS_ERR_BAD_ARGS` (malformed or mismatched `CMD_EXEC` arguments)

**`val_type` tags:**
- `0x00` = `VAL_NONE` (used on error; for `STATUS_ERR_UNSUPPORTED`, `val_i64` holds the offending builtin ID)
- `0x01` = `VAL_INT64`
- `0x02` = `VAL_BOOL` (`val_i64[0]`)
- `0x03` = `VAL_UNIT`
- `0x04` = `VAL_BYTESTRING` (`val_len` bytes follow header)
- `0x05` = `VAL_CONSTR` (tag in `val_i64`)
- `0x06` = `VAL_OPAQUE` (escaped closure/delay/pair/list/data)
- `0x07` = `VAL_BIGINT` (signed two's-complement little-endian integer in `val_bytes[0..val_len-1]`, up to 64 bytes = 512 bits)

### 3.4 `RSP_ERROR` (`0xFF`) — 1-Byte Error Code

- `0x01` = `ERR_BAD_CRC`
- `0x02` = `ERR_BAD_CMD`
- `0x03` = `ERR_BAD_LEN`
- `0x04` = `ERR_BUSY`
- `0x05` = `ERR_LOAD_OVERFLOW`
- `0x06` = `ERR_UNSUPPORTED`

---

## 4. Compact UPLC AST Image (`UPLC-IMG v1`) for `uplc-cek-bx`

`uplc-cek-bx` accepts a direct, 1-to-1 serialized UPLC 1.0.0 / 1.1.0 AST loaded via one or more `CMD_LOAD` chunks starting at byte offset `0`. No evaluation or optimization is performed on the host; every UPLC term node is executed in silicon by the hardware CEK machine.

### 4.1 Header (16 bytes, little-endian, offset `0..16`)

| Offset | Size | Field | Limits |
|---:|---:|---|---|
| `0` | 4 | `magic` | `"UIMG"` (`0x55 0x49 0x4D 0x47`) |
| `4` | 2 | `version` | `1` (`u16le`) |
| `6` | 2 | `root_node` | Root AST node index (`0 .. num_nodes-1`) |
| `8` | 2 | `num_nodes` | Number of 32-bit AST node words (`1 ..= 512`) |
| `10` | 2 | `num_ints` | Number of 64-bit integer pool entries (`0 ..= 128`) |
| `12` | 2 | `num_aux` | Number of 16-bit auxiliary node refs (`0 ..= 256`) |
| `14` | 2 | `bs_bytes` | Number of bytes in constant ByteString pool (`0 ..= 1024`) |

### 4.2 Sections (packed sequentially immediately after the 16-byte header)

1. `nodes`: `num_nodes × 4` bytes (`u32le` array)
2. `ints`: `num_ints × 8` bytes (`i64le` array)
3. `aux`: `num_aux × 2` bytes (`u16le` array)
4. `bs_pool`: `bs_bytes` raw bytes

### 4.3 32-Bit AST Node Word Layout (`node[31:0]`)

Bits `[31:28]` = 4-bit `opcode` (matches Plutus FLAT term tags `0..9`):

| Opcode | Term | Bit Layout |
|---:|---|---|
| `0` | `VAR` | `[11:0]` = 1-based De Bruijn index (`1..4095`) |
| `1` | `DELAY` | `[11:0]` = `body_node_id` |
| `2` | `LAM` | `[11:0]` = `body_node_id` |
| `3` | `APPLY` | `[23:12]` = `arg_node_id`, `[11:0]` = `func_node_id` |
| `4` | `CONST` | `[27:24]` = `const_kind` (see below), `[23:0]` = payload |
| `5` | `FORCE` | `[11:0]` = `inner_node_id` |
| `6` | `ERROR` | `[27:0]` = `0` |
| `7` | `BUILTIN` | `[7:0]` = standard Plutus FLAT builtin tag (`0..100`) |
| `8` | `CONSTR` | `[27:20]` = `tag` (`0..255`), `[19:12]` = `arity` (`0..15`), `[11:0]` = `aux_base` (`aux[aux_base .. aux_base+arity-1]` = field node IDs) |
| `9` | `CASE` | `[23:16]` = `num_branches` (`0..255`), `[11:0]` = `aux_base` (`aux[aux_base]` = scrutinee node ID; `aux[aux_base+1 .. aux_base+num_branches]` = branch node IDs) |

**`CONST` `const_kind` (`node[27:24]`):**
- `0` (`CK_INT64`): `[11:0]` = index in `ints[]`
- `1` (`CK_BYTESTRING`): `[23:12]` = `len` (`0..1024`), `[11:0]` = `offset` in `bs_pool[]`
- `2` (`CK_UNIT`): unused
- `3` (`CK_BOOL`): `[0]` = `0` (`False`) or `1` (`True`)
- `4` (`CK_PAIR`): `[23:12]` = `snd_node_id`, `[11:0]` = `fst_node_id` (both `CONST` nodes)
- `5` (`CK_LIST_NIL`): `[3:0]` = element type tag (`0=Int`, `1=ByteString`, `2=String`, `3=Unit`, `4=Bool`, `5=List`, `6=Pair`, `7=Data`) for runtime type checking in `mkCons`
- `6` (`CK_LIST_CONS`): `[23:12]` = `tail_node_id`, `[11:0]` = `head_node_id` (both `CONST` nodes; inherits element type from tail)
- `7` (`CK_DATA_I`): `[11:0]` = index in `ints[]`
- `8` (`CK_DATA_B`): `[23:12]` = `len`, `[11:0]` = `offset` in `bs_pool[]`
- `9` (`CK_DATA_CONSTR`): `[23:16]` = `tag`, `[11:0]` = `fields_list_const_node_id` (`CK_LIST_NIL` or `CK_LIST_CONS`)
- `10` (`CK_DATA_LIST`): `[11:0]` = `elems_list_const_node_id`
- `11` (`CK_BIGINT`): `[23:12]` = byte length (`1..=64`), `[11:0]` = `offset` in `bs_pool[]` (signed two's-complement little-endian multi-limb integer)
- `12` (`CK_DATA_MAP`): `[11:0]` = `pairs_list_const_node_id` (list of `CK_PAIR` of Data const nodes)
- `13` (`CK_STRING`): `[23:12]` = UTF-8 byte length (`0..1024`), `[11:0]` = `offset` in `bs_pool[]` (distinct runtime type from `CK_BYTESTRING`)

**Standard Plutus FLAT Builtin Tags (`opcode == 7`, `node[7:0]`):**
- `0`: `addInteger`, `1`: `subtractInteger`, `2`: `multiplyInteger`, `3`: `divideInteger`, `4`: `quotientInteger`, `5`: `remainderInteger`, `6`: `modInteger`
- `7`: `equalsInteger`, `8`: `lessThanInteger`, `9`: `lessThanEqualsInteger`
- `10`: `appendByteString`, `11`: `consByteString`, `12`: `sliceByteString`, `13`: `lengthOfByteString`, `14`: `indexByteString`, `15`: `equalsByteString`, `16`: `lessThanByteString`, `17`: `lessThanEqualsByteString`
- `18`: `sha2_256`, `19`: `sha3_256`, `20`: `blake2b_256`, `21`: `verifyEd25519Signature`
- `26`: `ifThenElse`, `27`: `chooseUnit`, `28`: `trace`
- `29`: `fstPair`, `30`: `sndPair`
- `31`: `chooseList`, `32`: `mkCons`, `33`: `headList`, `34`: `tailList`, `35`: `nullList`
- `36`: `chooseData`, `37`: `constrData`, `38`: `mapData`, `39`: `listData`, `40`: `iData`, `41`: `bData`, `42`: `unConstrData`, `43`: `unMapData`, `44`: `unListData`, `45`: `unIData`, `46`: `unBData`, `47`: `equalsData`, `48`: `mkPairData`, `49`: `mkNilData`, `50`: `mkNilPairData`, `51`: `serialiseData`
- `52`: `verifyEcdsaSecp256k1Signature`, `53`: `verifySchnorrSecp256k1Signature`
- `54..70`: `bls12_381_*`, `71`: `keccak_256`, `72`: `blake2b_224`, `86`: `ripemd_160`

---

## 5. Shared RTL Engine Interface (`bx_shell` ↔ Engine)

All hardware engines (`uplc_cek_engine` in `hw/cek/` and `<name>_core` emitted by `uplc2rtl`) MUST implement this exact Verilog-2005 port contract so they plug directly into `hw/bx/bx_shell.v`:

```verilog
module <engine_name> (
    input  wire        clk,             // Core clock (clk_core from bx_shell)
    input  wire        rst,             // Synchronous active-high reset

    // Soft reset pulse (from CMD_RESET)
    input  wire        eng_reset,

    // CMD_LOAD streaming write port (bytes already CRC16-verified by proto_framer)
    input  wire        load_wr_en,
    input  wire [15:0] load_wr_addr,
    input  wire [7:0]  load_wr_data,
    output wire        load_overflow,   // Combinational or latched flag if addr out of range

    // CMD_EXEC argument streaming port (replayed from CRC16-verified RX buffer right before exec_start)
    input  wire        arg_wr_en,
    input  wire [9:0]  arg_wr_addr,     // 0 .. exec_arg_len-1
    input  wire [7:0]  arg_wr_data,

    // Execution control
    input  wire        exec_start,      // 1-cycle pulse immediately after arg streaming finishes
    input  wire [9:0]  exec_arg_len,    // Total bytes streamed via arg_wr_en (0..512)
    output wire        exec_busy,       // High while executing (including cycle of exec_done or until exec_done)
    output wire        exec_done,       // 1-cycle pulse when result is ready

    // Result outputs (held stable from exec_done until next exec_start or eng_reset)
    output wire [7:0]  res_status,
    output wire [7:0]  res_val_type,
    output wire [63:0] res_val_i64,
    output wire [15:0] res_val_len,     // 0..256 when res_val_type == 0x04
    output wire [31:0] res_steps,
    output wire [15:0] res_peak_heap,
    output wire [15:0] res_peak_stack,

    // ByteString result read port (used by bx_shell when res_val_type == 0x04 && res_val_len > 0)
    // Synchronous 1-cycle read latency: res_rd_data is valid on the clock cycle after res_rd_addr is driven.
    input  wire [8:0]  res_rd_addr,
    output wire [7:0]  res_rd_data
);
```

### 5.1 Optional Streaming Extension Ports on `bx_shell` / `bx_shell_core` (for `CMD_STREAM` / Phase 2 PQ XIP)

Engines advertising `CAP_CRYPTO_XIP` (`bit 8`) or `CAP_QUANTUM_DINGO_PQ` (`bit 10`) connect the shell's streaming handshake ports (non-streaming engines tie `.stream_ready(1'b1)` and ignore the stream outputs):

```verilog
    output wire        stream_wr_en,      // Valid byte presented to engine (held stable until stream_ready)
    output wire [7:0]  stream_wr_data,    // Byte value
    output wire        stream_last,       // High ONLY on the final byte of a CMD_STREAM chunk with flags[1]==1 (FINAL)
    output wire [7:0]  stream_flags,      // Current chunk flags (bit0=FIRST, bit1=FINAL)
    output wire [7:0]  stream_builtin_id, // Current chunk builtin_id
    input  wire        stream_ready       // Engine ready/accept handshake; replay advances ONLY on stream_wr_en && stream_ready
```

`proto_framer` permits `CMD_STREAM` (`0x06`) while `exec_busy == 1` (for an active streaming execution), advances its replay buffer strictly on `stream_wr_en && stream_ready`, asserts `stream_last` exclusively on the very last byte of a `FINAL` (`flags[1] == 1`) chunk (or handles zero-length `FINAL` by asserting a terminal zero-byte EOF signal / completing cleanly), and aborts any active stream replay cleanly on early `exec_done` or `CMD_RESET`.

### Timing & Handshake Rules
1. **`CMD_LOAD`:** After verifying CRC16 on a `CMD_LOAD` frame with `offset` and `N` data bytes, `bx_shell` asserts `load_wr_en=1` for `N` consecutive cycles with `load_wr_addr = offset + i` and `load_wr_data = chunk[i]`. If `CAP_LOADABLE == 0`, `bx_shell` replies `RSP_ERROR(ERR_UNSUPPORTED)` directly without asserting `load_wr_en`. If `load_overflow` asserts during streaming, `bx_shell` replies `RSP_ERROR(ERR_LOAD_OVERFLOW)`.
2. **`CMD_EXEC`:** After verifying CRC16 on a `CMD_EXEC` frame with `LEN` payload bytes, `bx_shell` streams bytes `0..LEN-1` over `arg_wr_en`, `arg_wr_addr`, `arg_wr_data` for `LEN` cycles (0 cycles when `LEN == 0`), and on the very next cycle pulses `exec_start = 1` with `exec_arg_len = LEN`.
3. **Cycle counter:** `bx_shell` resets its 64-bit `cycles` counter to `1` on the cycle `exec_start == 1` and increments every `clk` cycle until `exec_done == 1`. Thus a 1-cycle combinational/registered engine pulsing `exec_done` on the cycle after `exec_start` reports `cycles = 1` (or `N` cycles for an `N`-cycle FSM).
4. **Result stability:** The engine MUST hold `res_status`, `res_val_type`, `res_val_i64`, `res_val_len`, `res_steps`, `res_peak_heap`, `res_peak_stack`, and `res_rd_data` backing memory stable from `exec_done` until the next `exec_start` or `eng_reset`.

---

## 6. Pin `B3` User LED Visual Feedback (`led_status.v`)

- **Idle (default / after reset):** slow heartbeat blink (~1 Hz, ~12% duty pulse).
- **Executing (`exec_busy == 1`):** rapid ~16 Hz activity flicker.
- **Accept (`STATUS_OK`):** solid ON for ~1.5 seconds after `exec_done`, then returns to slow heartbeat.
- **Error / Reject (`status != STATUS_OK`):** fast triple-blink error pattern (~8 Hz) for ~2.0 seconds after `exec_done`, then returns to slow heartbeat.

---

## 7. Shared Hardware Crypto (`hw/crypto/`) & Phase 2 XIP (`hw/xip/`) Port Contracts

To allow both `uplc-cek-bx` and `uplc2rtl` (via builtin tree-shaking) to instantiate identical, pre-verified cryptographic and multi-limb arithmetic cores without LUT duplication, all Phase 1 and Phase 2 hardware crypto modules conform to these exact Verilog-2005 interfaces.

### 7.1 Folded Hardware `sha256_core` (`hw/crypto/sha256_core.v`, target ≤ 700 LUTs)

```verilog
module sha256_core (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,          // 1-cycle pulse to begin a new message hash
    input  wire [15:0]  msg_len,        // Total message length in bytes (0..65535)
    input  wire         din_valid,      // Stream next message byte when din_ready == 1
    input  wire [7:0]   din_byte,
    output wire         din_ready,      // High when core can accept din_byte (or absorbing)
    output wire         done,           // 1-cycle pulse when digest is ready
    output wire [255:0] digest          // Big-endian SHA-256 digest (digest[255:248] = byte 0)
);
```

### 7.2 Folded Hardware `blake2b_core` (`hw/crypto/blake2b_core.v`, target ≤ 1,300 LUTs)

Supports both `blake2b_256` (`out_len_224 == 0`, 32 bytes) and `blake2b_224` (`out_len_224 == 1`, 28 bytes in `digest[255:32]`):

```verilog
module blake2b_core (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,          // 1-cycle pulse to begin a new message hash
    input  wire         out_len_224,    // 0 = 32 bytes (blake2b_256), 1 = 28 bytes (blake2b_224)
    input  wire [15:0]  msg_len,        // Total message length in bytes (0..65535)
    input  wire         din_valid,      // Stream next message byte when din_ready == 1
    input  wire [7:0]   din_byte,
    output wire         din_ready,
    output wire         done,           // 1-cycle pulse when digest is ready
    output wire [255:0] digest          // Big-endian digest (byte 0 at [255:248]; 28B for 224)
);
```

### 7.2b Shared Folded Hardware `keccak_core` (`hw/crypto/keccak_core.v`, target ≤ 900 LUTs)

Bit/lane-folded **Keccak-f[1600]** sponge engine supporting incremental absorb & multi-block squeeze for **SHAKE128** (`mode=0`, rate 168B, pad `0x1F`), **SHAKE256** (`mode=1`, rate 136B, pad `0x1F`), **`sha3_256`** (`mode=2`, rate 136B, pad `0x06`), and **`keccak_256`** (`mode=3`, rate 136B, pad `0x01`):

```verilog
module keccak_core (
    input  wire        clk,
    input  wire        rst,
    input  wire        init,            // Reset 1600-bit sponge state & latch mode
    input  wire [1:0]  mode,            // 0=SHAKE128, 1=SHAKE256, 2=SHA3_256, 3=KECCAK_256
    input  wire        absorb_valid,    // Absorb one byte when ready == 1
    input  wire [7:0]  absorb_byte,
    input  wire        finalize,        // Apply domain separator + pad10*1 and permute
    input  wire        squeeze_next,    // Advance squeeze byte (auto-permutes at rate boundary)
    output wire        ready,           // High when not permuting
    output wire        squeeze_valid,   // High when squeeze_byte is valid
    output wire [7:0]  squeeze_byte
);
```

### 7.3 Serial Multi-Limb `bigint_alu` (`hw/crypto/bigint_alu.v`)

32-bit limb serial signed two's-complement BigInt ALU (`MAX_LIMBS = 8` for 256-bit default; parameterizable up to `16` = 512-bit), implementing exact Plutus `divideInteger`/`modInteger` (floor toward `-∞`) vs `quotientInteger`/`remainderInteger` (truncate toward `0`):

```verilog
module bigint_alu #(
    parameter integer MAX_LIMBS = 8     // 8 * 32 = 256-bit signed two's-complement
) (
    input  wire        clk,
    input  wire        rst,
    // Operand load/store interface (32-bit limbs, index 0 = LSW .. MAX_LIMBS-1 = MSW)
    input  wire        op_wr_en,
    input  wire        op_wr_sel,       // 0 = operand A, 1 = operand B
    input  wire [3:0]  op_wr_idx,
    input  wire [31:0] op_wr_data,
    // Operation trigger
    input  wire        start,
    input  wire [3:0]  opcode,          // 0=ADD,1=SUB,2=MUL,3=DIV_FLOOR,4=MOD_FLOOR,
                                        // 5=QUOT_TRUNC,6=REM_TRUNC,7=EQ,8=LT,9=LE
    output wire        busy,
    output wire        done,            // 1-cycle pulse
    output wire        err_div_zero,    // 1 if B == 0 on div/mod/quot/rem
    output wire        err_overflow,    // 1 if result exceeds MAX_LIMBS*32 signed bits
    output wire        cmp_result,      // Valid on EQ/LT/LE
    // Result read port (32-bit limbs)
    input  wire [3:0]  res_rd_idx,
    output wire [31:0] res_rd_data
);
```

### 7.4 Phase 2 On-Chip RV32I SPI-Flash XIP Crypto Coprocessor (`hw/xip/crypto_xip_coproc.v`, target ≤ 1,100 LUTs)

Executes RV32I firmware **XIP directly from TinyFPGA BX's onboard 1 MB SPI Flash at `0x50000+`** (safely above user bitstream at `0x28000`) to implement rare Plutus V3 asymmetric/hash builtins (`verifyEd25519Signature`, `verifyEcdsaSecp256k1Signature`, `verifySchnorrSecp256k1Signature`, `keccak_256`, `sha3_256`, `ripemd_160`, `bls12_381_*`) 100% on-chip with zero host CPU callbacks:

```verilog
module crypto_xip_coproc #(
    parameter [23:0] FLASH_BASE_ADDR = 24'h050000
) (
    input  wire        clk,
    input  wire        rst,

    // Shared 1 KB Mailbox RAM port (host/engine side; accessible when busy == 0)
    input  wire        mb_wr_en,
    input  wire [9:0]  mb_addr,
    input  wire [7:0]  mb_wdata,
    output wire [7:0]  mb_rdata,

    // Request / completion handshake
    input  wire        req_valid,       // 1-cycle pulse to invoke XIP crypto firmware
    input  wire [7:0]  req_builtin_id,  // Standard Plutus FLAT builtin tag
    input  wire [9:0]  req_arg_len,     // Payload length in mailbox [0..req_arg_len-1]
    output wire        busy,
    output wire        resp_done,       // 1-cycle pulse on completion
    output wire [7:0]  resp_status,     // 0x00=OK, 0x01=ERR_EVAL, 0x06=ERR_UNSUPPORTED
    output wire        resp_bool,       // For boolean verify* builtins
    output wire [9:0]  resp_out_len,    // Output byte length in mailbox [0..resp_out_len-1]

    // TinyFPGA BX onboard SPI Flash pins (AT25SF081)
    output wire        spi_ss,          // Active-low CS# (pin F7)
    output wire        spi_sck,         // SPI Clock (pin G7)
    output wire        spi_mosi,        // SPI_IO0 (pin G6)
    input  wire        spi_miso         // SPI_IO1 (pin H7)
);
```

#### Mailbox Argument Packing (Engine → XIP Firmware)
- `keccak_256` (`71`), `sha3_256` (`19`), `ripemd_160` (`86`): `msg[0..req_arg_len-1]` → outputs 32B (or 20B for RIPEMD-160) in mailbox `[0..resp_out_len-1]`.
- `verifyEd25519Signature` (`21`): `vk_len:u16le`, `vk[vk_len]`, `msg_len:u16le`, `msg[msg_len]`, `sig_len:u16le`, `sig[sig_len]` → `resp_bool` (`1` = valid, `0` = invalid; bad key/sig length → `resp_status = 0x01`).
- `verifyEcdsaSecp256k1Signature` (`52`): `vk_len:u16le`, `vk`, `hash_len:u16le`, `hash`, `sig_len:u16le`, `sig` → `resp_bool` (requires 33B compressed vk, 32B msg hash, 64B compact r||s sig; else `resp_status = 0x01`).
- `verifySchnorrSecp256k1Signature` (`53`): `vk_len:u16le`, `vk`, `msg_len:u16le`, `msg`, `sig_len:u16le`, `sig` → `resp_bool` (BIP-340: 32B x-only vk, arbitrary msg, 64B sig; else `resp_status = 0x01`).
- `bls12_381_*` (`54..70`): packed lengths + operand bytes (48B G1 compressed, 96B G2 compressed, 32B scalar LE, or serialized MlResult) → outputs result bytes in mailbox or `resp_bool` for `equal`/`finalVerify`.
- **QuantumDingo Post-Quantum Verifiers (`0xE0..0xE4`, via mailbox or `CMD_STREAM`):**
  - `0xE0` (`224`): `verifySlhDsaSha2_128s` (FIPS 205) — 32B pk + msg + 7,856B sig streamed over hardware `sha256_core` MMIO in ~1–2 KB RAM → `resp_bool`.
  - `0xE1` (`225`): `verifyFnDsa512` (Falcon-512) — 897B pk + msg + 666B sig, 100% integer 14-bit NTT mod `q = 12289` + hardware `keccak_core` SHAKE256 (zero FP!) → `resp_bool`.
  - `0xE2` (`226`): `verifyMlDsa44` (FIPS 204, k=4, l=4) — 23-bit integer NTT mod `q = 8380417` + on-the-fly $\hat{A}_{i,j}$ row streaming via hardware `keccak_core` SHAKE128/256 in ≤ 6 KB RAM → `resp_bool`.
  - `0xE3` (`227`): `verifyMlDsa65` (FIPS 204, k=6, l=5) — same on-the-fly streaming architecture in ≤ 6 KB RAM → `resp_bool`.
  - `0xE4` (`228`): `verifyMlDsa87` (FIPS 204, k=8, l=7) — same on-the-fly streaming architecture in ≤ 6 KB RAM → `resp_bool`.

