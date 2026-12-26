"""Exercise stream parsing and tampering natively, independent of RTL tests."""
import ctypes as ct
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

fw = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(fw))
from pq_vectors import PARAMETERS, vectors

(fw / "build").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=fw / "build") as temp:
    work = Path(temp)
    for src in ("pq.c", "pq_twiddles.h"):
        shutil.copy(fw / src, work)
    (work / "xip.h").write_text("""
#include <stdint.h>
static unsigned (*io)(unsigned, unsigned);
void install(unsigned (*f)(unsigned,unsigned)) { io=f; }
static unsigned stream_byte(void) { return io(0,0); }
static void sha_init(unsigned len) { io(1,len); }
static void sha_put(unsigned byte) { io(2,byte); }
static unsigned sha_get(void) { return io(3,0); }
static void k_init(unsigned mode) { io(4,mode); }
static void k_put(unsigned byte) { io(5,byte); }
static void k_final(void) { io(6,0); }
static unsigned k_get(void) { return io(7,0); }
static inline uint64_t mul32(uint32_t a,uint32_t b) { return (uint64_t)a*b; }
""")
    lib = work / "pq.so"
    subprocess.run(["clang", "-std=c11", "-Werror", "-Wall", "-Wextra", "-Wvla",
                    "-pedantic", "-Os", "-fPIC",
                    "-dynamiclib" if sys.platform == "darwin" else "-shared",
                    "pq.c", "-o", str(lib)], check=True, cwd=work, timeout=90)
    native = ct.CDLL(str(lib))


class Registers:
    error = None

    def access(self, op, x):
        try:
            if op == 0:
                return next(self.data, 256)
            if op == 1:
                self.sha = bytearray()
                self.size = x
            if op == 2:
                self.sha.append(x & 255)
                if len(self.sha) == self.size:
                    self.digest = iter(hashlib.sha256(self.sha).digest())
            if op == 3:
                assert len(self.sha) == self.size
                return next(self.digest)
            if op == 4:
                self.shake = (hashlib.shake_128, hashlib.shake_256)[x]()
            if op == 5:
                self.shake.update(bytes([x & 255]))
            if op == 6:
                self.out = iter(self.shake.digest(4096))
            if op == 7:
                return next(self.out)
        except Exception as exc:
            self.error = exc
        return 0


regs = Registers()
callback = ct.CFUNCTYPE(ct.c_uint, ct.c_uint, ct.c_uint)(regs.access)
native.install(callback)


def check(tag, msg, record, valid, case):
    regs.data = iter(record)
    box = ct.create_string_buffer(msg, 1024)
    result = native.pq_verify(tag, box, len(msg))
    assert regs.error is None, regs.error
    assert (result == valid if valid >= 0 else result <= 0), (tag, case, result)


for tag, msg, record, valid in vectors():
    msg = bytes.fromhex(msg)
    check(tag, msg, record, valid, "signature")
    if not valid:
        continue
    n, m, rows, z = PARAMETERS[tag]
    check(tag, msg, record[:-1], -1, "short")
    check(tag, msg, record+b"\x00", -1, "suffix")
    check(tag, msg, record[:n-1], -1, "partial key")
    if tag > 225:
        bad = bytearray(record)
        bad[n+m-1] = 255
        check(tag, msg, bad, -1, "invalid hint count")
        bad = bytearray(record)
        bad[n+8*rows:n+8*rows+3] = bytes(3)
        check(tag, msg, bad, -1, "norm")
        bad = bytearray(record)
        bad[n+m+85] ^= 1
        check(tag, msg, bad, -1, "mismatched replay")
    if tag == 225:
        for pair in (b"\x01\x01", b"\xff\x00"):
            bad = bytearray(record)
            bad[n+41:n+43] = pair
            check(tag, msg, bad, -1, "invalid s2")
        bad = bytearray(record)
        bad[-1] |= 128
        check(tag, msg, bad, -1, "padding")
print("PASS PQ signatures and malformed streams")
