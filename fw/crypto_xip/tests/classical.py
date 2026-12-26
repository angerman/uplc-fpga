"""Native checks of firmware code with hashlib behind the SHA-256 registers.

Run from the project root via
timeout 180 nix develop -c python3 fw/crypto_xip/tests/classical.py

Add --rtl after build.sh and hw/xip/sim.sh to check the compact ECDSA
boundary cases through the firmware mailbox and Verilator as well.

classical.vec uses RFC 8032 test 1, the k256 0.13.4 ECDSA recovery-ID 0
fixture (SHA-256 of "example message"), and BIP-340 test vector 0. Each
valid signature is followed by the same input with its final bit flipped.
"""
import ctypes as ct
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

FW = Path(__file__).resolve().parents[1]
BUILD = FW / "build"
BUILD.mkdir(exist_ok=True)

# Copy only the translation units under test so the stub header cannot be
# confused with the production MMIO definitions. No test code is linked
# into the XIP binary.
with tempfile.TemporaryDirectory(dir=BUILD) as temp:
    work = Path(temp)
    for name in ("verify.c", "micro_ecc.inc", "ed25519.c"):
        shutil.copy(FW / name, work)
    (work / "xip.h").write_text("""
#include <stdint.h>
static inline uint64_t mul32(uint32_t a, uint32_t b) { return (uint64_t)a*b; }
void sha_init(unsigned len);
void sha_put(unsigned byte);
unsigned sha_get(void);
""")
    (work / "registers.c").write_text("""
#include "xip.h"
static void (*init_fn)(unsigned);
static void (*put_fn)(unsigned);
static unsigned (*get_fn)(void);
void hooks(void (*i)(unsigned), void (*p)(unsigned), unsigned (*g)(void)) {
    init_fn = i;
    put_fn = p;
    get_fn = g;
}
void sha_init(unsigned n) { init_fn(n); }
void sha_put(unsigned b) { put_fn(b); }
unsigned sha_get(void) { return get_fn(); }
""")
    lib = work / "check.so"
    subprocess.run(["clang", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Wvla",
                    "-pedantic", "-Os", "-fPIC",
                    "-dynamiclib" if sys.platform == "darwin" else "-shared",
                    "verify.c", "ed25519.c", "registers.c", "-o", str(lib)],
                   check=True, timeout=90, cwd=work)
    native = ct.CDLL(str(lib))


class Sha:
    def init(self, n):
        self.buf = bytearray()
        self.n = n
        self.pos = 0

    def put(self, b):
        self.buf.append(b)

    def get(self):
        if len(self.buf) != self.n or self.pos >= 32:
            self.error = True
            return 0
        b = sha256(self.buf).digest()[self.pos]
        self.pos += 1
        return b

    error = False


sha = Sha()
writer = ct.CFUNCTYPE(None, ct.c_uint)
reader = ct.CFUNCTYPE(ct.c_uint)
callbacks = (writer(sha.init), writer(sha.put), reader(sha.get))
native.hooks(*callbacks)
native.verify.argtypes = (ct.c_uint, ct.c_char_p, ct.c_char_p, ct.c_uint, ct.c_char_p)


def verify(tag, pk, msg, sig):
    result = native.verify(tag, pk, msg, len(msg), sig)
    assert not sha.error
    return result


def unpack(s):
    pkt = bytes.fromhex(s)
    out = []
    for _ in range(3):
        n = int.from_bytes(pkt[:2], "little")
        out.append(pkt[2:2+n])
        pkt = pkt[2+n:]
    assert not pkt
    return out


valid = {}
ecdsa_vectors = {}
for line in (FW / "classical.vec").read_text().splitlines():
    tag, pkt, _, status, expected, _ = line.split()
    tag = int(tag)
    args = unpack(pkt)
    result = verify(tag, *args)
    assert (int(result < 0), int(result == 1)) == (int(status), int(expected)), line
    if tag == 52:
        ecdsa_vectors[args[2]] = line
    if expected == "1":
        valid[tag] = args

pk, msg, sig = valid[21]
order = 2**252 + 27742317777372353535851937790883648493
s = int.from_bytes(sig[32:], "little")
assert verify(21, pk, msg, sig[:32] + (s+order).to_bytes(32, "little")) == 0
for y in (0, 1, 2**255-20, 2**255-19, 2**255-18, 2**255+1):
    encoded = y.to_bytes(32, "little")
    assert verify(21, encoded, msg, sig) == 0
    assert verify(21, pk, msg, encoded+sig[32:]) == 0
# The equation alone accepts the neutral key and neutral R with S=0.
neutral = bytes([1]) + bytes(31)
assert verify(21, neutral, msg, neutral + bytes(32)) == 0

pk, msg, sig = valid[52]
n = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141
s = int.from_bytes(sig[32:], "big")
assert verify(52, pk, msg, sig[:32] + (n-s).to_bytes(32, "big")) == 0
assert verify(52, b"\x04"+pk[1:], msg, sig) == -1
assert verify(52, pk, msg, bytes(64)) == 0
assert verify(52, pk, msg, bytes(32) + sig[32:]) == 0
assert verify(52, pk, msg, sig[:32] + bytes(32)) == 0
assert verify(52, pk, msg, n.to_bytes(32, "big") + bytes(32)) == -1
assert verify(52, pk, msg, bytes(32) + n.to_bytes(32, "big")) == -1
assert verify(52, b"\x04"+pk[1:], msg, bytes(64)) == -1

pk, msg, sig = valid[53]
assert verify(53, pk, msg, sig[:32] + n.to_bytes(32, "big")) == 0
assert verify(53, pk, msg, bytes([255])*32 + sig[32:]) == 0
assert verify(53, bytes([255])*32, msg, sig) == -1
zero = ecdsa_vectors[bytes(64)]
bad_r = ecdsa_vectors[n.to_bytes(32, "big") + (1).to_bytes(32, "big")]
assert zero.split()[3:5] == ["0", "0"]
assert bad_r.split()[3:5] == ["1", "0"]
print("Classical signatures passed native vector and encoding checks", flush=True)
if sys.argv[1:] == ["--rtl"]:
    subprocess.run(["build/obj/Vsim"], cwd=FW.parents[1] / "hw/xip",
                   input=f"{zero}\n{bad_r}\n", text=True, check=True, timeout=600)
