# TinyFPGA BX USB shell

Run `hw/bx/test_bx.sh` from the checkout. It enters the repository Nix
shell, tests the Verilog-2005 interfaces, builds both Verilator models,
and synthesizes and routes the loopback. Outputs live in `hw/bx/build/`.
The script checks `SB_LUT4` counts in the two Yosys JSON netlists and
checks both routed clocks in nextpnr's `timing.json`. IceTime's
`top.rpt` is a separate topological estimate across the entire design.
Both netlists use `synth_ice40 -nocarry` to avoid a packed constant LUT
feedback path that makes IceTime report a loop. The script checks the
whole design against the slower 16 MHz constraint in IceTime and
independently checks the 48 MHz USB and 16 MHz core paths in nextpnr.
The script creates `top.bin` with `icepack -s` without programming a board.

The device advertises development VID/PID `1209:2101`, USB 2.0 FS,
one CDC ACM function, interrupt IN `81`, bulk OUT `02` and bulk IN `82`
(hex). The IDs are example values. Use an assigned pair for distribution.
Open the system ACM device in raw mode. The device stores the requested
line coding, initially 115200 8N1. Neither baud rate nor DTR gates USB data.

## Integration

* For a hardware engine, connect `bx_shell.clk_core` to `clk`,
  `bx_shell.rst` to `rst`, and match the other engine port names in
  [the protocol](../../docs/PROTOCOL.md#5-shared-rtl-engine-interface-bx_shell--engine).
  The default is 16 MHz. `CORE_CLK_48MHZ=1` selects the USB clock.
  Adjust the nextpnr clock names for the synthesized top. The included
  `clocks.py` targets the default two-clock loopback.
* The engine stays in reset until USB configuration. A USB reset clears
  both mailboxes and resets the shell. A protocol RESET pulses only
  `eng_reset` and clears the execution indication.
* For byte-level simulation, instantiate `bx_shell_core` with
  `proto_framer.v` and `led_status.v`. Drive `clk` and synchronous `rst`.
  Each stream transfers a byte on a rising edge with valid and ready high.
  Hold data and valid through stalls. The loopback top returns the EXEC
  argument block size as a one-cycle INT64 result.
* Supply eight-byte ASCII literal parameters with trailing padding, e.g.
  `.DESIGN_ID({"CEK-BX",16'b0})`. LOAD reports the next absolute offset
  and the length accepted in this chunk.
* Set capability bit 8 or 10 to accept STREAM during execution. Start
  with FIRST and sequence zero. Increment the sequence for each chunk,
  keep the builtin ID fixed, and wait for the ACK before the next chunk.
  The ACK echoes the sequence and accepted byte count for that chunk.
  A byte transfers on `stream_wr_en && stream_ready`. Data, flags, ID and
  `stream_last` stay stable through stalls. Only the last byte of FINAL
  carries `stream_last`. An empty FINAL closes the stream with a zero-byte
  ACK and no write. Early completion or a valid RESET cancels outstanding
  replay without a chunk ACK. Tie `stream_ready` high on other engines.
* Argument decoding belongs to the engine. Assert result signals by
  `exec_done` and keep them stable until the next start or reset. ByteString
  and BigInt use the synchronous one-cycle result port. Oversize commands
  receive an immediate length error and the receiver drains their declared
  payload and checksum before looking for another frame. An idle gap of
  `FRAME_TIMEOUT_CYCLES` core clocks (default 1,600,000 or 100 ms at
  16 MHz) clears an incomplete frame or discard without timing out replay.
