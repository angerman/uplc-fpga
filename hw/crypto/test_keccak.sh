#!/usr/bin/env bash
# test_keccak.sh -- Verilator FIPS 202 tests for hw/crypto/keccak_core.v
# Modes: SHAKE128, SHAKE256, sha3_256, keccak_256 (ethereum).
# Covers empty/abc, rate-boundary and multi-rate absorb, squeeze > 2 rates.
# Run from repo root inside `nix develop`:  ./hw/crypto/test_keccak.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRYPTO_DIR="$SCRIPT_DIR"
BUILD="$CRYPTO_DIR/build/keccak_test"
mkdir -p "$BUILD"


# --- generate expected vectors (hashlib for SHA3/SHAKE; pure Keccak for mode 3)
VECTORS="$BUILD/vectors.txt"
python3 - "$VECTORS" <<'PY'
import hashlib, sys
RC=[0x0000000000000001,0x0000000000008082,0x800000000000808A,0x8000000080008000,
0x000000000000808B,0x0000000080000001,0x8000000080008081,0x8000000000008009,
0x000000000000008A,0x0000000000000088,0x0000000080008009,0x000000008000000A,
0x000000008000808B,0x800000000000008B,0x8000000000008089,0x8000000000008003,
0x8000000000008002,0x8000000000000080,0x000000000000800A,0x800000008000000A,
0x8000000080008081,0x8000000000008080,0x0000000080000001,0x8000000080008008]
RO=[[0,36,3,41,18],[1,44,10,45,2],[62,6,43,15,61],[28,55,25,21,56],[27,20,39,8,14]]
M=(1<<64)-1
def rol(v,n): return ((v<<n)|(v>>(64-n)))&M if n else v
def keccak_f(st):
    for rc in RC:
        C=[st[x]^st[x+5]^st[x+10]^st[x+15]^st[x+20] for x in range(5)]
        D=[C[(x-1)%5]^rol(C[(x+1)%5],1) for x in range(5)]
        for x in range(5):
            for y in range(5): st[x+5*y]^=D[x]
        B=[0]*25
        for x in range(5):
            for y in range(5):
                B[y+5*((2*x+3*y)%5)]=rol(st[x+5*y],RO[x][y])
        for x in range(5):
            for y in range(5):
                st[x+5*y]=B[x+5*y]^((~B[(x+1)%5+5*y])&B[(x+2)%5+5*y]&M)
        st[0]^=rc
    return st
def sponge(msg,rate,sep,outlen):
    st=[0]*25; pos=0
    data=bytearray(msg); data.append(sep)
    while len(data)%rate: data.append(0)
    data[-1]|=0x80
    for off in range(0,len(data),rate):
        blk=data[off:off+rate]
        for i,b in enumerate(blk):
            st[(i//8)] ^= b<<((i%8)*8)
        keccak_f(st)
    out=bytearray()
    while len(out)<outlen:
        for i in range(rate):
            out.append((st[i//8]>>((i%8)*8))&0xff)
        if len(out)<outlen: keccak_f(st)
    return bytes(out[:outlen])
assert sponge(b'',136,0x01,32).hex()=="c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"
assert sponge(b'abc',136,0x01,32).hex()=="4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45"
assert sponge(b'abc',136,0x06,32).hex()==hashlib.sha3_256(b'abc').hexdigest()
def pat(n): return bytes(((i*31+7)&0xff) for i in range(n))
def emit(f,mode,outlen,msg,exp):
    f.write(f"{mode} {outlen} {msg.hex() or '-'} {exp.hex()}\n")
with open(sys.argv[1],'w') as f:
    # SHAKE128 (rate 168): empty, abc, rate-1/rate/rate+1, multi-block, squeeze>2 rates
    emit(f,0,32,b'',hashlib.shake_128(b'').digest(32))
    emit(f,0,32,b'abc',hashlib.shake_128(b'abc').digest(32))
    for n in (167,168,169):
        emit(f,0,200,pat(n),hashlib.shake_128(pat(n)).digest(200))
    emit(f,0,400,pat(511),hashlib.shake_128(pat(511)).digest(400))
    # SHAKE256 (rate 136)
    emit(f,1,32,b'',hashlib.shake_256(b'').digest(32))
    emit(f,1,32,b'abc',hashlib.shake_256(b'abc').digest(32))
    for n in (135,136,137):
        emit(f,1,200,pat(n),hashlib.shake_256(pat(n)).digest(200))
    emit(f,1,400,pat(511),hashlib.shake_256(pat(511)).digest(400))
    # sha3_256
    emit(f,2,32,b'',hashlib.sha3_256(b'').digest())
    emit(f,2,32,b'abc',hashlib.sha3_256(b'abc').digest())
    for n in (135,136,137,300):
        emit(f,2,32,pat(n),hashlib.sha3_256(pat(n)).digest())
    # keccak_256 (ethereum, pad 0x01)
    emit(f,3,32,b'',sponge(b'',136,0x01,32))
    emit(f,3,32,b'abc',sponge(b'abc',136,0x01,32))
    for n in (135,136,137,300):
        emit(f,3,32,pat(n),sponge(pat(n),136,0x01,32))
PY

timeout 480 verilator -MAKEFLAGS "CXX=$(command -v c++) LINK=$(command -v c++)" \
    --cc --exe --build -j 2 --top-module keccak_core --Mdir "$BUILD/obj" \
    "$CRYPTO_DIR/keccak_core.v" "$CRYPTO_DIR/tb_keccak.cpp" >"$BUILD/build.log"
timeout 120 "$BUILD/obj/Vkeccak_core" "$VECTORS"
timeout 480 yosys -ql "$BUILD/synth.log" -p "read_verilog $CRYPTO_DIR/keccak_core.v; synth_ice40 -top keccak_core -json $BUILD/keccak_core.json; check -assert"
python3 - "$BUILD/keccak_core.json" <<'PY'
import collections, json, sys
with open(sys.argv[1]) as f:
    counts = collections.Counter(c['type'] for c in json.load(f)['modules']['keccak_core']['cells'].values())
lut = counts['SB_LUT4']
ebr = sum(n for k,n in counts.items() if k.startswith("SB_RAM40_4K"))
print(f"keccak_core {lut} LUT4, {ebr} EBR")
if not 0 < lut <= 900:
    sys.exit("Keccak LUT4 limit exceeded")
PY
