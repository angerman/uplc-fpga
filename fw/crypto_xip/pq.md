# QuantumDingo verification

Pass the raw message in the 1 KiB mailbox with its byte count in
`req_arg_len`. Hold each input byte and `stream_valid` until
`stream_ready` is high. Set `stream_last` on the last byte of the entire
record. A verifier may finish early on invalid input. Stop sending the
record when the coprocessor replies.

All records start with the raw public key followed by the raw signature.
There are no object envelopes, lengths, prehashes or context bytes.
SLH-DSA and FN-DSA need only this single pass. For ML-DSA, append
`k - 1` copies of the packed z vector from the original signature.
The table gives zero-based half-open offsets relative to the signature.

| ID | Algorithm | Key bytes | Signature bytes | z slice | Extra copies | Total stream bytes |
|---|---|---:|---:|---|---:|---:|
| 224 | SLH-DSA-SHA2-128s | 32 | 7856 | — | 0 | 7888 |
| 225 | FN-DSA-512 | 897 | 666 | — | 0 | 1563 |
| 226 | ML-DSA-44 | 1312 | 2420 | [32,2336) | 3 | 10644 |
| 227 | ML-DSA-65 | 1952 | 3309 | [48,3248) | 5 | 21261 |
| 228 | ML-DSA-87 | 2592 | 4627 | [64,4544) | 7 | 38579 |

ML-DSA-87's packed t1 and z require 7040 bytes together. The firmware
keeps t1, verifies the first row as it reads the signature, and compares
each replay's SHA-256 digest with the original before using its row.
Each consumed t1 row becomes storage for encoded w1. The first 248 bytes
of the mailbox become scratch space once SHAKE256 has absorbed the message.
The sender only repeats bytes. All verification, including ExpandA and
challenge sampling, runs on the coprocessor.

The FN-DSA format follows `pornin/go-fn-dsa v0.3.0`, including the NTT
public key, little-endian packing, message representative, canonical zero
padding and infinity norm limit of 840. The two NTT tables in
`pq_twiddles.h` contain `2^32 * root^bit_reverse(i) mod q`, with reversal
over log2(n) bits. INV is the inverse of q modulo 2^32 and SCALE is
2^64/n modulo q.

## Fixtures

`pq_vectors.txt` stores one positive test per algorithm as decimal ID,
hex message, hex public key and hex signature. To regenerate these
test-only keys and signatures with the pinned Go dependencies, run
`timeout 120 go run -mod=readonly /absolute/path/to/pq_vectors.go` inside
the reference pq-devnet module. The generator checks each signature and
verifies that flipping bit zero of signature byte 85 invalidates it.

From the FPGA repository root, `timeout 120 nix develop -c python3
fw/crypto_xip/pq_vectors.py` emits all ten XIP test records. The script
applies the same test mutation before assembling the stream, so the
negative cases include consistent replays.
