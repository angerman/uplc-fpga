#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""
TinyFPGA BX bootloader flasher with direct-libusb support on macOS.

Why this exists:
  1. On macOS, opening /dev/cu.usbmodem* for the TinyFPGA BX bootloader
     (VID:PID 1209:2100) can hang in AppleUSBACMControl.
  2. Upstream tinyprog/__init__.py skips libusb on macOS because of
     `if not d.is_kernel_driver_active(1)`, even though macOS allows libusb
     to claim CDC Data interface 1 directly without detaching a kernel driver.

This script claims interface 1 directly via PyUSB/libusb on macOS (and falls
back to tinyprog's standard ports on Linux), programs bitstreams (-p) and/or
SPI-Flash userdata images (-u FILE -a 0x50000, e.g. RV32I XIP crypto firmware)
with sector-level skip/verify in ~4-8 seconds, and boots into the user image.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import shutil
import sys
import time
from pathlib import Path
from typing import List, Optional, Tuple


def _bootstrap_tinyprog_env() -> None:
    """Ensure tinyprog and pyusb are importable, borrowing Nix tinyprog's Python if needed."""
    try:
        import tinyprog  # noqa: F401
        import usb.core  # noqa: F401
        return
    except ImportError:
        pass

    tp_bin = shutil.which("tinyprog")
    if tp_bin:
        tp_path = Path(tp_bin).resolve()
        wrapped = tp_path.parent / ".tinyprog-wrapped"
        candidate = wrapped if wrapped.is_file() else tp_path
        try:
            txt = candidate.read_text(errors="ignore")
        except OSError:
            txt = ""
        first_line = txt.splitlines()[0] if txt else ""
        site_dirs = re.findall(r"'([^']*/site-packages)'", txt)
        if first_line.startswith("#!"):
            interp = first_line[2:].strip().split()[0]
            if (
                interp
                and os.path.exists(interp)
                and os.path.realpath(interp) != os.path.realpath(sys.executable)
                and os.environ.get("UPLC_BX_FLASH_REEXEC") != "1"
            ):
                env = os.environ.copy()
                env["UPLC_BX_FLASH_REEXEC"] = "1"
                if site_dirs:
                    prev = env.get("PYTHONPATH", "")
                    env["PYTHONPATH"] = ":".join(site_dirs + ([prev] if prev else []))
                os.execve(interp, [interp, __file__, *sys.argv[1:]], env)
        for d in site_dirs:
            if d not in sys.path:
                sys.path.insert(0, d)


_bootstrap_tinyprog_env()

import tinyprog  # type: ignore  # noqa: E402


class DirectLibusbPort:
    """Direct libusb bulk I/O port for TinyFPGA BX CDC Data interface 1 on macOS."""

    def __init__(self, dev, timeout_ms: int = 5000):
        import usb.util  # type: ignore

        self._util = usb.util
        self.device = dev
        self.timeout_ms = timeout_ms
        cfg = dev.get_active_configuration()
        intf = cfg[(1, 0)]
        self.intf_num = intf.bInterfaceNumber
        self.ep_out = None
        self.ep_in = None
        for ep in intf:
            if usb.util.endpoint_direction(ep.bEndpointAddress) == usb.util.ENDPOINT_OUT:
                self.ep_out = ep
            else:
                self.ep_in = ep
        if self.ep_out is None or self.ep_in is None:
            raise tinyprog.PortError("TinyFPGA BX interface 1 missing bulk OUT/IN endpoints")
        self._buf = bytearray()

    def __str__(self) -> str:
        port = self.device.port_number if self.device.port_number is not None else "?"
        return f"libusb {self.device.bus}.{port} (intf {self.intf_num})"

    def __enter__(self) -> "DirectLibusbPort":
        import usb.core  # type: ignore

        try:
            self._util.claim_interface(self.device, self.intf_num)
        except usb.core.USBError as e:
            raise tinyprog.PortError(f"Failed to claim USB interface {self.intf_num}: {e}") from e
        return self

    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        try:
            self._util.release_interface(self.device, self.intf_num)
        except Exception:
            pass
        try:
            self._util.dispose_resources(self.device)
        except Exception:
            pass

    def write(self, data) -> None:
        import usb.core  # type: ignore

        raw = bytes(data)
        off = 0
        try:
            while off < len(raw):
                written = self.ep_out.write(raw[off:], timeout=self.timeout_ms)
                if written <= 0:
                    raise tinyprog.PortError("USB bulk OUT write returned 0 bytes")
                off += written
        except usb.core.USBError as e:
            raise tinyprog.PortError(f"Failed to write to USB: {e}") from e

    def flush(self) -> None:
        pass

    def read(self, length: int) -> bytearray:
        import usb.core  # type: ignore

        if length <= 0:
            return bytearray()
        deadline = time.monotonic() + (self.timeout_ms / 1000.0)
        try:
            while len(self._buf) < length:
                rem_ms = int(max(1, (deadline - time.monotonic()) * 1000))
                if time.monotonic() >= deadline:
                    raise tinyprog.PortError(
                        f"Timed out reading {length} bytes from USB bootloader (got {len(self._buf)})"
                    )
                chunk = self.ep_in.read(max(64, length - len(self._buf)), timeout=rem_ms)
                if chunk:
                    self._buf.extend(chunk)
        except usb.core.USBError as e:
            raise tinyprog.PortError(f"Failed to read from USB: {e}") from e
        out = bytearray(self._buf[:length])
        del self._buf[:length]
        return out


def validate_bitstream(path: Path) -> bytes:
    data = path.read_bytes()
    if not (130_000 <= len(data) <= 140_000):
        raise ValueError(
            f"{path}: expected iCE40LP8K bitstream of ~135,100 bytes, got {len(data)}"
        )
    if b"\x7e\xaa\x99\x7e" not in data[:256]:
        raise ValueError(f"{path}: missing iCE40 sync word 7E AA 99 7E in first 256 bytes")
    return data


def find_bootloader_port(
    device_id: str,
    serial_port: Optional[str],
    force_pyserial: bool,
    wait_seconds: float,
):
    vid_s, pid_s = device_id.split(":")
    vid, pid = int(vid_s, 16), int(pid_s, 16)
    deadline = time.monotonic() + max(0.0, wait_seconds)

    while True:
        if serial_port:
            return tinyprog.SerialPort(serial_port)

        if platform.system() == "Darwin" and not force_pyserial:
            import usb.core  # type: ignore

            devs = list(usb.core.find(idVendor=vid, idProduct=pid, find_all=True))
            if devs:
                return DirectLibusbPort(devs[0])
        else:
            ports = tinyprog.get_ports(device_id)
            if ports:
                return ports[0]

        if time.monotonic() >= deadline:
            break
        time.sleep(0.25)

    hint = (
        "Press the physical reset button on TinyFPGA BX to enter bootloader mode (1209:2100)."
    )
    raise RuntimeError(f"No TinyFPGA BX bootloader found for {device_id}. {hint}")


def parse_addr(s: str) -> int:
    return int(s, 0)


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(
        description="Flash TinyFPGA BX bitstreams and/or SPI-Flash userdata (macOS direct-libusb safe)."
    )
    ap.add_argument("bitstream_pos", nargs="?", help="Optional positional iCE40LP8K .bin bitstream")
    ap.add_argument("-p", "--program", dest="bitstream", help="Program iCE40LP8K .bin bitstream to userimage")
    ap.add_argument("-u", "--userdata", help="Program userdata binary (e.g. hw/xip/build/crypto_xip.bin)")
    ap.add_argument("-a", "--addr", type=parse_addr, default=None, help="Flash address for --userdata (default: 0x50000 / TinyMeta userdata start)")
    ap.add_argument("-d", "--id", dest="device_id", default="1209:2100", help="Bootloader USB VID:PID (default: 1209:2100)")
    ap.add_argument("-c", "--com", dest="port", default=None, help="Explicit serial device (not recommended on macOS 1209:2100)")
    ap.add_argument("--pyserial", action="store_true", help="Force pyserial instead of macOS direct libusb")
    ap.add_argument("-m", "--meta", action="store_true", help="Print bootloader metadata JSON and exit")
    ap.add_argument("--fast", action="store_true", help="Erase+write+verify full range instead of skipping matching 4KB sectors")
    ap.add_argument("--no-boot", action="store_true", help="Stay in bootloader after programming instead of booting user image")
    ap.add_argument("--wait", type=float, default=0.0, help="Wait up to N seconds for bootloader 1209:2100 to appear")
    args = ap.parse_args(argv)

    if args.bitstream_pos and args.bitstream:
        ap.error("Specify bitstream either positionally or with -p/--program, not both")
    bitstream_path = Path(args.bitstream or args.bitstream_pos) if (args.bitstream or args.bitstream_pos) else None
    userdata_path = Path(args.userdata) if args.userdata else None

    if not args.meta and bitstream_path is None and userdata_path is None:
        ap.error("Specify at least one of BITSTREAM (-p), --userdata (-u), or --meta (-m)")

    bitstream_bytes: Optional[bytes] = validate_bitstream(bitstream_path) if bitstream_path else None
    userdata_bytes: Optional[bytes] = userdata_path.read_bytes() if userdata_path else None

    t0 = time.monotonic()
    port = find_bootloader_port(args.device_id, args.port, args.pyserial, args.wait)
    print(f"[flash_bx] Opened TinyFPGA BX bootloader via {port}", flush=True)

    with port:
        prog = tinyprog.TinyProg(port, progress=lambda msg: print(f"  {msg}", flush=True) if isinstance(msg, str) else None)
        if not prog.is_bootloader_active():
            raise RuntimeError("TinyFPGA BX bootloader did not respond to SPI flash wake/JEDEC ID")

        jedec = prog.read_id()
        meta = prog.meta.root
        if args.meta:
            print(json.dumps({"port": str(port), "jedec_id": bytes(jedec).hex(), "meta": meta}, indent=2))
            return 0

        img_start, img_end = prog.meta.userimage_addr_range()
        ud_start, ud_end = prog.meta.userdata_addr_range()

        if userdata_bytes is not None:
            uaddr = ud_start if args.addr is None else args.addr
            if uaddr < ud_start or (uaddr + len(userdata_bytes)) > ud_end:
                raise ValueError(
                    f"userdata range 0x{uaddr:x}..0x{uaddr + len(userdata_bytes):x} outside "
                    f"TinyMeta userdata 0x{ud_start:x}..0x{ud_end:x}"
                )
            print(f"[flash_bx] Programming userdata {userdata_path} ({len(userdata_bytes):,} B) @ 0x{uaddr:05x}...", flush=True)
            ok = prog.program_bitstream_fast(uaddr, userdata_bytes) if args.fast else prog.program_bitstream(uaddr, userdata_bytes)
            if not ok:
                raise RuntimeError(f"Verification failed for userdata {userdata_path}")

        if bitstream_bytes is not None:
            if (img_start + len(bitstream_bytes)) > img_end:
                raise ValueError(
                    f"bitstream ({len(bitstream_bytes)} B) exceeds userimage slot 0x{img_start:x}..0x{img_end:x}"
                )
            print(f"[flash_bx] Programming bitstream {bitstream_path} ({len(bitstream_bytes):,} B) @ 0x{img_start:05x}...", flush=True)
            ok = prog.program_bitstream_fast(img_start, bitstream_bytes) if args.fast else prog.program_bitstream(img_start, bitstream_bytes)
            if not ok:
                raise RuntimeError(f"Verification failed for bitstream {bitstream_path}")

        if not args.no_boot:
            print("[flash_bx] Booting user image...", flush=True)
            prog.boot()

    elapsed = time.monotonic() - t0
    print(f"[flash_bx] Done in {elapsed:.2f}s!", flush=True)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"flash_bx: {exc}", file=sys.stderr)
        sys.exit(1)
