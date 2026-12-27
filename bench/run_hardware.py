#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""
Live physical TinyFPGA BX silicon verification & benchmark runner.

Exercises the physical TinyFPGA BX over USB-CDC (/dev/cu.usbmodem*) through
the shipped `uplc-bx` CLI:
  1. USB-CDC link reliability stress (500x 64B-frame PING + 200x 519B frames).
  2. All 4 XIP hashes (sha2_256, sha3_256, keccak_256, ripemd_160).
  3. All 10 QuantumDingo pq.vec vectors (SLH-DSA-SHA2-128s, FN-DSA-512,
     ML-DSA-44/65/87 valid + tampered) + 2 early-reject stream-drain checks.
  4. All 8 classical.vec vectors (Ed25519, secp256k1 ECDSA incl. CIP-49 0-sig
     & >=N, secp256k1 Schnorr BIP-340).
  5. BLS12-381 G1 vectors from bls.vec (IDs 54..60; pass --include-g2 for G2).

Writes bench/hardware_results.json and updates bench/RESULTS.md when
bench/results.json is present.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

REPO = Path(__file__).resolve().parent.parent
UPLC_BX = REPO / "cli/uplc-bx/target/release/uplc-bx"
DUMMY_PROG = REPO / "examples/vesting_validator.flat"


def detect_port(explicit: Optional[str], wait_s: float = 10.0) -> str:
    if explicit:
        return explicit
    dl = time.monotonic() + wait_s
    while True:
        cands = sorted(glob.glob("/dev/cu.usbmodem*")) + sorted(glob.glob("/dev/ttyACM*"))
        if cands:
            return cands[0]
        if time.monotonic() >= dl:
            raise RuntimeError("No /dev/cu.usbmodem* or /dev/ttyACM* device found")
        time.sleep(0.25)


def crc16(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if (crc & 0x8000) else (crc << 1) & 0xFFFF
    return crc


def mk_frame(cmd: int, payload: bytes) -> bytes:
    hdr = bytes([cmd]) + struct.pack("<H", len(payload))
    return b"UP" + hdr + payload + struct.pack("<H", crc16(hdr + payload))


def usb_cdc_stress(port: str, ping_iters: int = 500, big_iters: int = 200) -> Dict[str, Any]:
    """Stress-test real USB-CDC TTY reliability (exact 64B + multi-packet 519B frames)."""
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attrs = termios.tcgetattr(fd)
    old = list(attrs)
    try:
        attrs[0] = 0
        attrs[1] = 0
        attrs[2] = (attrs[2] & ~(termios.CSIZE | termios.PARENB)) | termios.CS8 | termios.CREAD | termios.CLOCAL
        attrs[3] = 0
        attrs[4] = termios.B115200
        attrs[5] = termios.B115200
        attrs[6][termios.VMIN] = 1
        attrs[6][termios.VTIME] = 0
        termios.tcsetattr(fd, termios.TCSANOW, attrs)

        def write_all(data: bytes) -> None:
            mv = memoryview(data)
            off = 0
            while off < len(data):
                _, w, _ = select.select([], [fd], [], 5.0)
                if not w:
                    raise TimeoutError(f"serial write timeout at {off}/{len(data)}")
                off += os.write(fd, mv[off:])

        def read_exact(n: int, timeout: float = 2.0) -> bytes:
            buf = bytearray()
            dl = time.monotonic() + timeout
            while len(buf) < n:
                rem = dl - time.monotonic()
                if rem <= 0:
                    raise TimeoutError(f"serial read timeout got {len(buf)}/{n}B: {buf[:24].hex()}")
                r, _, _ = select.select([fd], [], [], rem)
                if not r:
                    raise TimeoutError(f"serial read select timeout got {len(buf)}/{n}B: {buf[:24].hex()}")
                d = os.read(fd, n - len(buf))
                if d:
                    buf.extend(d)
            return bytes(buf)

        # Reset first
        write_all(mk_frame(0x03, b""))
        assert read_exact(7, 2.0) == mk_frame(0x80, b"")

        # 1. Exact 64B frames (57B payload -> triggers ZLP path on every single packet!)
        t0 = time.monotonic()
        for i in range(ping_iters):
            msg = bytes([(i * 7 + j) & 0xFF for j in range(57)])
            write_all(mk_frame(0x01, msg))
            got = read_exact(64, 2.0)
            assert got == mk_frame(0x81, msg), f"57B PING mismatch at iter={i}"
        t_ping_ms = (time.monotonic() - t0) * 1000.0

        # 2. Multi-packet 519B OUT frames (8x64B + 7B) -> 8B RSP_ERROR(UNSUPPORTED)
        t1 = time.monotonic()
        exp_err = mk_frame(0xFF, b"\x06")
        for i in range(big_iters):
            payload = bytes([(i * 37 + j) & 0xFF for j in range(512)])
            write_all(mk_frame(0x04, payload))
            got = read_exact(8, 2.0)
            assert got == exp_err, f"519B frame mismatch at iter={i}: {got.hex()}"
        t_big_ms = (time.monotonic() - t1) * 1000.0

        return {
            "ping_64b_passed": ping_iters,
            "ping_64b_total": ping_iters,
            "ping_64b_ms": round(t_ping_ms, 1),
            "bulk_519b_passed": big_iters,
            "bulk_519b_total": big_iters,
            "bulk_519b_ms": round(t_big_ms, 1),
        }
    finally:
        try:
            termios.tcsetattr(fd, termios.TCSANOW, old)
        except Exception:
            pass
        os.close(fd)


def run_uplc_bx(port: str, bid: int, mb_hex: str, stream_path: Optional[Path] = None, timeout_s: int = 320) -> Dict[str, Any]:
    cmd = [
        str(UPLC_BX), "run", str(DUMMY_PROG),
        "--port", port, "--json",
        "--args", f"int:{bid}", f"bs:{mb_hex}",
    ]
    if stream_path is not None:
        cmd.extend(["--stream", str(stream_path)])
    p = subprocess.run(cmd, cwd=REPO, capture_output=True, text=True, timeout=timeout_s, check=False)
    if p.returncode not in (0, 2) or not p.stdout.strip():
        raise RuntimeError(f"uplc-bx failed (rc={p.returncode}, bid={bid}):\nstdout={p.stdout}\nstderr={p.stderr}")
    return json.loads(p.stdout)


def parse_status_code(status_str: str) -> int:
    table = {
        "OK": 0,
        "ERR_EVAL": 1,
        "ERR_TYPE": 2,
        "ERR_DIV_ZERO": 3,
        "ERR_OOM": 4,
        "ERR_BAD_PROG": 5,
        "ERR_BAD_ARGS": 7,
    }
    if status_str.startswith("UNSUPPORTED_BUILTIN("):
        return 6
    return table.get(status_str, -1)


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify & benchmark physical TinyFPGA BX silicon.")
    ap.add_argument("--port", default=None, help="USB-CDC device path (auto-detected if omitted)")
    ap.add_argument("--flash", action="store_true", help="Flash crypto_xip.bin + uplc-pq-xip-bx.bin via scripts/flash_bx.py first")
    ap.add_argument("--wait-boot", type=float, default=15.0, help="Seconds to wait for bootloader/user port")
    ap.add_argument("--include-g2", action="store_true", help="Also run slower BLS12-381 G2 operations (IDs 61..67)")
    ap.add_argument("--skip-bls", action="store_true", help="Skip BLS12-381 G1/G2 operations")
    ap.add_argument("--skip-classical", action="store_true", help="Skip Ed25519/secp256k1 classical vectors")
    args = ap.parse_args()

    t_all = time.monotonic()
    flash_s: Optional[float] = None
    if args.flash:
        tf0 = time.monotonic()
        subprocess.run(
            [
                sys.executable, str(REPO / "scripts/flash_bx.py"),
                "-u", str(REPO / "hw/xip/build/crypto_xip.bin"), "-a", "0x50000",
                "-p", str(REPO / "build/uplc-pq-xip-bx.bin"),
                "--wait", str(args.wait_boot),
            ],
            cwd=REPO, check=True,
        )
        flash_s = round(time.monotonic() - tf0, 2)
        time.sleep(1.5)

    port = detect_port(args.port, wait_s=args.wait_boot)
    print(f"[hw] Using physical TinyFPGA BX at {port}", flush=True)

    # Probe board info
    p_info = subprocess.run([str(UPLC_BX), "info", "--port", port, "--json"], cwd=REPO, capture_output=True, text=True, check=True, timeout=15)
    board_info = json.loads(p_info.stdout)
    print(f"[hw] Board INFO: {board_info}", flush=True)
    assert board_info["design_id"] == "XIP-BX", f"Expected XIP-BX bitstream, got {board_info}"

    # 1. USB-CDC link stress
    print("[hw] 1/5 USB-CDC link stress (500x 64B ZLP PING + 200x 519B bulk OUT)...", flush=True)
    stress = usb_cdc_stress(port, ping_iters=500, big_iters=200)
    print(f"  PASS 500/500 64B PING ({stress['ping_64b_ms']}ms), 200/200 519B bulk ({stress['bulk_519b_ms']}ms)", flush=True)

    # 2. XIP Hashes
    print("[hw] 2/5 Hardware-accelerated & XIP hashes...", flush=True)
    hash_results: List[Dict[str, Any]] = []
    for name, bid, msg_hex, exp_hex in [
        ("sha2_256 (\"abc\")", 18, "616263", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        ("sha3_256 (\"abc\")", 19, "616263", "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532"),
        ("keccak_256 (\"abc\")", 71, "616263", "4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45"),
        ("ripemd_160 (\"abc\")", 86, "616263", "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc"),
    ]:
        j = run_uplc_bx(port, bid, msg_hex)
        assert j["status"] == "OK" and j["val_type"] == "BYTESTRING", j
        got = str(j["value"]).lower().removeprefix("0x")
        assert got == exp_hex, f"{name}: got {got} != {exp_hex}"
        row = {"name": name, "id": bid, "cycles": j["cycles"], "silicon_ms": round(j["silicon_us"] / 1000.0, 3), "host_ms": round(j["host_ms"], 2), "passed": True}
        hash_results.append(row)
        print(f"  PASS {name:24s} cycles={j['cycles']:8,d} silicon={row['silicon_ms']:7.3f}ms host={row['host_ms']:7.2f}ms", flush=True)

    # 3. ALL 10 QuantumDingo pq.vec vectors + 2 early-reject stream-drain checks
    print("[hw] 3/5 ALL 10 QuantumDingo PQ vectors + 2 early-reject stream-drain tests...", flush=True)
    p_vec = subprocess.run([sys.executable, str(REPO / "fw/crypto_xip/pq_vectors.py")], cwd=REPO, capture_output=True, text=True, check=True)
    pq_lines = [ln.split() for ln in p_vec.stdout.splitlines() if ln.strip()]
    pq_labels = {
        224: "SLH-DSA-SHA2-128s",
        225: "FN-DSA-512",
        226: "ML-DSA-44",
        227: "ML-DSA-65",
        228: "ML-DSA-87",
    }
    pq_results: List[Dict[str, Any]] = []
    with tempfile.TemporaryDirectory(prefix="uplc_hw_pq_") as td:
        tdp = Path(td)
        for idx, parts in enumerate(pq_lines):
            bid = int(parts[0])
            mb_hex = "" if parts[1] == "-" else parts[1]
            stream_bytes = bytes.fromhex(parts[2])
            exp_st = int(parts[3])
            exp_ok = int(parts[4]) == 1
            sf = tdp / f"pq_{idx}.bin"
            sf.write_bytes(stream_bytes)
            j = run_uplc_bx(port, bid, mb_hex, stream_path=sf)
            assert parse_status_code(j["status"]) == exp_st and j["val_type"] == "BOOL" and bool(j["value"]) == exp_ok, f"pq[{idx}] mismatch: {j}"
            kind = "valid accept" if exp_ok else "tampered reject"
            name = f"{pq_labels[bid]} ({kind})"
            row = {
                "name": name, "id": bid, "stream_bytes": len(stream_bytes),
                "expected": exp_ok, "got": bool(j["value"]),
                "cycles": j["cycles"], "silicon_ms": round(j["silicon_us"] / 1000.0, 2),
                "host_ms": round(j["host_ms"], 1), "passed": True,
            }
            pq_results.append(row)
            print(f"  PASS {name:36s} ({len(stream_bytes):5d}B) cycles={j['cycles']:11,d} silicon={row['silicon_ms']:8.2f}ms host={row['host_ms']:8.1f}ms", flush=True)

        # Early-reject stream-drain tests
        for ename, idx, mut in [
            ("FN-DSA-512 (early-reject byte 0 drain)", 2, lambda b: b.__setitem__(0, 0xFF)),
            ("ML-DSA-44 (early-reject z[0] drain)", 4, lambda b: b.__setitem__(slice(1344, 1347), b"\x00\x00\x00")),
        ]:
            parts = pq_lines[idx]
            bid = int(parts[0])
            mb_hex = "" if parts[1] == "-" else parts[1]
            arr = bytearray.fromhex(parts[2])
            mut(arr)
            sf = tdp / f"early_{idx}.bin"
            sf.write_bytes(arr)
            j = run_uplc_bx(port, bid, mb_hex, stream_path=sf)
            assert j["status"] == "OK" and j["val_type"] == "BOOL" and j["value"] is False, f"{ename}: {j}"
            row = {
                "name": ename, "id": bid, "stream_bytes": len(arr),
                "expected": False, "got": False,
                "cycles": j["cycles"], "silicon_ms": round(j["silicon_us"] / 1000.0, 2),
                "host_ms": round(j["host_ms"], 1), "passed": True,
            }
            pq_results.append(row)
            print(f"  PASS {ename:36s} ({len(arr):5d}B) cycles={j['cycles']:11,d} silicon={row['silicon_ms']:8.2f}ms host={row['host_ms']:8.1f}ms", flush=True)

    # 4. ALL 8 classical.vec vectors
    classical_results: List[Dict[str, Any]] = []
    if not args.skip_classical:
        print("[hw] 4/5 ALL 8 classical Plutus V3 signature vectors (Ed25519 + secp256k1 ECDSA/Schnorr)...", flush=True)
        cl_names = [
            "verifyEd25519Signature (RFC 8032, valid)",
            "verifyEd25519Signature (tampered)",
            "verifyEcdsaSecp256k1Signature (valid)",
            "verifyEcdsaSecp256k1Signature (tampered)",
            "verifyEcdsaSecp256k1Signature (CIP-49 zero sig -> False)",
            "verifyEcdsaSecp256k1Signature (r >= n -> ERR_EVAL)",
            "verifySchnorrSecp256k1Signature (BIP-340, valid)",
            "verifySchnorrSecp256k1Signature (tampered)",
        ]
        cl_lines = [ln.split() for ln in (REPO / "fw/crypto_xip/classical.vec").read_text().splitlines() if ln.strip()]
        for idx, parts in enumerate(cl_lines):
            bid = int(parts[0])
            mb_hex = "" if parts[1] == "-" else parts[1]
            exp_st = int(parts[3])
            exp_ok = int(parts[4]) == 1
            j = run_uplc_bx(port, bid, mb_hex)
            got_st = parse_status_code(j["status"])
            assert got_st == exp_st, f"classical[{idx}] status mismatch: {j}"
            if exp_st == 0:
                assert j["val_type"] == "BOOL" and bool(j["value"]) == exp_ok, f"classical[{idx}] bool mismatch: {j}"
            name = cl_names[idx] if idx < len(cl_names) else f"classical[{idx}] id={bid}"
            row = {
                "name": name, "id": bid, "status": j["status"], "value": j["value"],
                "cycles": j["cycles"], "silicon_ms": round(j["silicon_us"] / 1000.0, 2),
                "host_ms": round(j["host_ms"], 1), "passed": True,
            }
            classical_results.append(row)
            print(f"  PASS {name:56s} cycles={j['cycles']:11,d} silicon={row['silicon_ms']:9.2f}ms host={row['host_ms']:9.1f}ms", flush=True)

    # 5. BLS12-381 G1 (and optionally G2) vectors from bls.vec
    bls_results: List[Dict[str, Any]] = []
    if not args.skip_bls:
        bls_names = {
            54: "bls12_381_G1_add",
            55: "bls12_381_G1_neg",
            56: "bls12_381_G1_scalarMul",
            57: "bls12_381_G1_equal",
            58: "bls12_381_G1_compress",
            59: "bls12_381_G1_uncompress",
            60: "bls12_381_G1_hashToGroup",
            61: "bls12_381_G2_add",
            62: "bls12_381_G2_neg",
            63: "bls12_381_G2_scalarMul",
            64: "bls12_381_G2_equal",
            65: "bls12_381_G2_compress",
            66: "bls12_381_G2_uncompress",
            67: "bls12_381_G2_hashToGroup",
        }
        max_id = 67 if args.include_g2 else 60
        print(f"[hw] 5/5 BLS12-381 vectors (IDs 54..{max_id})...", flush=True)
        bls_lines = [ln.split() for ln in (REPO / "fw/crypto_xip/bls.vec").read_text().splitlines() if ln.strip()]
        for idx, parts in enumerate(bls_lines):
            bid = int(parts[0])
            if bid > max_id:
                continue
            mb_hex = "" if parts[1] == "-" else parts[1]
            exp_st = int(parts[3])
            exp_ok = int(parts[4]) == 1
            exp_out = None if parts[5] == "-" else parts[5].lower()
            j = run_uplc_bx(port, bid, mb_hex)
            got_st = parse_status_code(j["status"])
            assert got_st == exp_st, f"bls[{idx}] id={bid} status mismatch: {j}"
            if exp_st == 0:
                if exp_out is not None:
                    got_hex = str(j["value"]).lower().removeprefix("0x")
                    assert j["val_type"] == "BYTESTRING" and got_hex == exp_out, f"bls[{idx}] id={bid} hex mismatch: {got_hex} != {exp_out}"
                else:
                    assert j["val_type"] == "BOOL" and bool(j["value"]) == exp_ok, f"bls[{idx}] id={bid} bool mismatch: {j}"
            suffix = ""
            if exp_st != 0:
                suffix = " (invalid -> ERR_EVAL)"
            elif exp_out is None:
                suffix = f" ({exp_ok})"
            name = bls_names.get(bid, f"bls_{bid}") + suffix
            row = {
                "name": name, "id": bid, "status": j["status"],
                "cycles": j["cycles"], "silicon_ms": round(j["silicon_us"] / 1000.0, 2),
                "host_ms": round(j["host_ms"], 1), "passed": True,
            }
            bls_results.append(row)
            print(f"  PASS {name:42s} cycles={j['cycles']:11,d} silicon={row['silicon_ms']:9.2f}ms host={row['host_ms']:9.1f}ms", flush=True)

    summary = {
        "port": port,
        "flash_s": flash_s,
        "board_info": board_info,
        "usb_stress": stress,
        "hashes": hash_results,
        "pq": pq_results,
        "classical": classical_results,
        "bls": bls_results,
        "elapsed_s": round(time.monotonic() - t_all, 2),
    }
    out_json = REPO / "bench/hardware_results.json"
    out_json.write_text(json.dumps(summary, indent=2) + "\n")
    print(f"\n[hw] ALL PHYSICAL SILICON TESTS PASSED in {summary['elapsed_s']}s! Wrote {out_json}", flush=True)

    # Refresh bench/RESULTS.md if bench/results.json exists
    res_json = REPO / "bench/results.json"
    if res_json.exists():
        sys.path.insert(0, str(REPO / "bench"))
        import run_benchmarks as rb  # type: ignore

        rb.write_markdown_report(json.loads(res_json.read_text()), REPO / "bench/RESULTS.md")
        print("[hw] Refreshed bench/RESULTS.md with live physical-silicon measurements.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
