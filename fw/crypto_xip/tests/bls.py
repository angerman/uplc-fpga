"""Replay BLS vectors against the portable firmware with native SHA and FIFO.

Run from the project root with
timeout 240 nix develop -c python3 fw/crypto_xip/tests/bls.py

Fixtures were generated with uplcrane's native libblst.a. Points are the
standard generators, their doubles and negatives. The pairing fixtures
compare e(2G1,3G2) with e(6G1,G2) and with e(6G1,2G2), respectively.
"""
import ctypes as ct
from hashlib import sha256
from pathlib import Path
from shutil import copy
import subprocess
import sys
import tempfile

fw = Path(__file__).resolve().parents[1]
subprocess.run([sys.executable, "prepare_blst.py"], check=True, cwd=fw, timeout=90)
with tempfile.TemporaryDirectory(dir=fw / "build") as d:
    work = Path(d)
    copy(fw / "bls.c", work)
    (work / "xip.h").write_text("""
#include <stdint.h>
#include <stddef.h>
static unsigned (*fifo)(void);
static void (*start)(unsigned), (*put)(unsigned);
static unsigned (*get)(void);
void set_hooks(unsigned (*s)(void), void (*i)(unsigned),
               void (*p)(unsigned), unsigned (*g)(void)) {
    fifo = s;
    start = i;
    put = p;
    get = g;
}
static unsigned stream_byte(void) { return fifo(); }
static void sha_init(unsigned n) { start(n); }
static void sha_put(unsigned x) { put(x); }
static unsigned sha_get(void) { return get(); }
""")
    out = work / "bls.so"
    subprocess.run(["clang", "-std=c11", "-Werror=vla", "-Os", "-fPIC",
                    "-ffreestanding", "-fno-delete-null-pointer-checks",
                    "-dynamiclib" if sys.platform == "darwin" else "-shared",
                    f"-I{fw}", "bls.c", "-o", str(out)], cwd=work,
                   timeout=120, check=True)
    lib = ct.CDLL(str(out))


class Registers:
    error = False

    def init(self, length):
        self.buf = bytearray()
        self.length = length
        self.pos = 0

    def put(self, value):
        self.buf.append(value & 255)

    def get(self):
        if self.pos >= 32 or self.length != len(self.buf):
            self.error = True
            return 0
        result = sha256(self.buf).digest()[self.pos]
        self.pos += 1
        return result

    def stream(self):
        return next(self.src, 256)


reg = Registers()
writer = ct.CFUNCTYPE(None, ct.c_uint)
reader = ct.CFUNCTYPE(ct.c_uint)
hooks = reader(reg.stream), writer(reg.init), writer(reg.put), reader(reg.get)
lib.set_hooks(*hooks)


def check(tag, message, stream, expected):
    box = ct.create_string_buffer(message, 1024)
    reg.src = iter(stream)
    size = lib.bls(tag, box, len(message))
    actual = size if size <= 1 else box.raw[:size]
    assert not reg.error and actual == expected, (tag, actual, expected)


rows = (fw / "bls.vec").read_text().splitlines()
for line in rows:
    tag, buf, more, status, truth, out = line.split()
    msg = bytes.fromhex(buf)
    extra = b"" if more == "-" else bytes.fromhex(more)
    expect = -1 if int(status) else int(truth) if out == "-" else bytes.fromhex(out)
    check(int(tag), msg, extra, expect)
    if int(tag) >= 69:
        check(int(tag), msg, extra[:-1], -1)
        check(int(tag), msg, extra + b"\0", -1)
        check(int(tag), msg[:2] + bytes([255])*48 + msg[50:], extra, -1)
print(f"BLS native checks passed for {len(rows)} vectors and malformed streams")
