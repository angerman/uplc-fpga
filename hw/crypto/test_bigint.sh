#!/usr/bin/env bash
# Regression for hw/crypto/bigint_alu.v (Verilog-2005, PROTOCOL.md 7.3).
# Runnable from the repo root inside `nix develop`:
#   nix develop -c bash hw/crypto/test_bigint.sh
# Covers 256-bit and 512-bit ADD/SUB/MUL/EQ/LT/LE, DIV_FLOOR/MOD_FLOOR/
# QUOT_TRUNC/REM_TRUNC in all four sign combinations, zero, overflow edges,
# the golden pair -1234567890123456789012345678901234567890 /
# 1000000000000000000000000000007, and a fixed-seed random regression.
# Artifacts go to hw/crypto/build/bigint_test/. Also reports synth_ice40
# statistics for MAX_LIMBS=8 and MAX_LIMBS=16.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD="$SCRIPT_DIR/build/bigint_test"
mkdir -p "$BUILD"
cd "$ROOT" || exit 1

echo "== generating vectors =="
timeout 30 python3 - "$BUILD" <<'PYEOF'
import random, sys
outdir = sys.argv[1]
OPS = {"ADD":0,"SUB":1,"MUL":2,"DIVF":3,"MODF":4,"QUOT":5,"REM":6,"EQ":7,"LT":8,"LE":9}
GOLD_A = -1234567890123456789012345678901234567890
GOLD_B =  1000000000000000000000000000007

def wrap(x, W):
    m = 1 << W
    x %= m
    return x - m if x >= (1 << (W-1)) else x

def fits(x, W):
    return -(1 << (W-1)) <= x <= (1 << (W-1)) - 1

def trunc_divmod(a, b):
    q = abs(a)//abs(b)
    if (a < 0) != (b < 0): q = -q
    return q, a - q*b

def golden(op, a, b, W):
    ln = W//32
    if op in (3,4,5,6) and b == 0:
        return (1, 0, 0)
    if op == 0: exact = a+b
    elif op == 1: exact = a-b
    elif op == 2: exact = a*b
    elif op == 3: exact = a//b            # floor
    elif op == 4: exact = a % b           # floor mod (sign of divisor)
    elif op == 5: exact = trunc_divmod(a,b)[0]
    elif op == 6: exact = trunc_divmod(a,b)[1]
    elif op == 7: return (0, 0, 1 if a == b else 0)
    elif op == 8: return (0, 0, 1 if a < b else 0)
    else:         return (0, 0, 1 if a <= b else 0)
    return (0, 0 if fits(exact, W) else 1, wrap(exact, W))

def limbs(x, W):
    return [(x >> (32*i)) & 0xFFFFFFFF for i in range(W//32)]

def emit(f, opname, a, b, W):
    op = OPS[opname]
    a = wrap(a, W); b = wrap(b, W)
    dz, ovf, res_or_cmp = golden(op, a, b, W)
    cmpv = res_or_cmp if op >= 7 else 0
    res = 0 if op >= 7 else res_or_cmp
    toks = [str(op), str(dz), str(ovf), str(cmpv)]
    toks += ["%08x" % v for v in limbs(a, W)]
    toks += ["%08x" % v for v in limbs(b, W)]
    toks += ["%08x" % v for v in limbs(res, W)]
    f.write(" ".join(toks) + "\n")

def gen(W, path, seed):
    rng = random.Random(seed)
    mx = (1 << (W-1)) - 1; mn = -(1 << (W-1))
    cases = []
    # zero / units / all ops
    for op in OPS:
        cases += [(op, 0, 0), (op, 0, 1), (op, 1, 0), (op, -1, -1), (op, 1, -1)]
    # four sign combinations, exact and inexact, for the 4 div/rem ops
    for (a,b) in [(7,2),(-7,2),(7,-2),(-7,-2),(100,-10),(-100,10),
                  (1,3),(-1,3),(1,-3),(-1,-3),(0,5),(0,-5)]:
        for op in ("DIVF","MODF","QUOT","REM"):
            cases.append((op, a, b))
    # cmp sign orderings
    for (a,b) in [(0,0),(0,-1),(-1,0),(5,5),(-5,5),(5,-5),(-7,-3),(-3,-7)]:
        for op in ("EQ","LT","LE"):
            cases.append((op, a, b))
    # overflow edges
    for op in ("ADD","SUB","MUL","DIVF","MODF","QUOT","REM","LT","LE","EQ"):
        cases += [(op, mx, 1), (op, mn, -1), (op, mn, 1), (op, mx, -1),
                  (op, mx, mx), (op, mn, mn)]
    cases += [("ADD", mx, mx), ("SUB", mn, mx), ("SUB", mx, mn),
              ("MUL", 1 << (W//2), 1 << (W//2)), ("MUL", mn, -1),
              ("DIVF", mn, -1), ("QUOT", mn, -1), ("DIVF", mn, 1),
              ("MODF", mn, -1), ("REM", mn, -1)]
    # limb-boundary values
    for k in (1, 31, 32, 33, 63, 64, 65, W-1):
        for op in ("ADD","SUB","MUL","DIVF","QUOT","LT"):
            cases.append((op, 1 << k, (1 << (k//2)) + 1))
            cases.append((op, -(1 << k), (1 << (k//2)) + 1))
    # golden pair under every opcode
    for op in OPS:
        cases.append((op, GOLD_A, GOLD_B))
        cases.append((op, GOLD_B, GOLD_A))
        cases.append((op, GOLD_A, -GOLD_B))
        cases.append((op, -GOLD_A, GOLD_B))
    # division by zero
    for op in ("DIVF","MODF","QUOT","REM"):
        cases.append((op, 5, 0)); cases.append((op, -5, 0)); cases.append((op, 0, 0))
    with open(path, "w") as f:
        for (op,a,b) in cases: emit(f, op, a, b, W)
        # random regression
        for n in range(400):
            op = rng.choice(list(OPS.keys()))
            kind = rng.randrange(4)
            if kind == 0:
                a = rng.getrandbits(W) - (1 << (W-1)) if rng.random() < 0.5 else rng.getrandbits(W-1)
                b = rng.getrandbits(W) - (1 << (W-1)) if rng.random() < 0.5 else rng.getrandbits(W-1)
            elif kind == 1:
                a = rng.randint(-10**6, 10**6); b = rng.randint(-1000, 1000)
            elif kind == 2:
                a = rng.randint(mx-1000, mx) if rng.random() < 0.5 else rng.randint(mn, mn+1000)
                b = rng.randint(-3, 3)
            else:
                a = rng.getrandbits(64) * (1 if rng.random() < 0.5 else -1)
                b = rng.getrandbits(33) * (1 if rng.random() < 0.5 else -1)
            if rng.random() < 0.02: b = 0
            emit(f, op, a, b, W)
    return len(cases)

for (W, name, seed) in [(256, "vectors256.txt", 12345), (512, "vectors512.txt", 67890)]:
    n = gen(W, f"{outdir}/{name}", seed)
    print(f"{name}: {n} explicit + 400 random cases (W={W})")
PYEOF

for n in 8 16; do
    bits=$((32*n))
    echo "== Verilator $bits bits =="
    obj="$BUILD/obj_$bits"
    log="$BUILD/verilator_$bits.log"
    timeout 480 verilator --binary --timing -Wno-TIMESCALEMOD \
        -MAKEFLAGS "CXX=$(command -v c++) LINK=$(command -v c++)" \
        -j 2 --top-module tb_bigint -GMAX_LIMBS="$n" --Mdir "$obj" \
        hw/crypto/bigint_alu.v hw/crypto/tb_bigint.v -o sim >"$log" 2>&1 || {
            tail -30 "$log"
            exit 1
        }
    timeout 360 "$obj/sim" "+VECTORS=$BUILD/vectors$bits.txt" >"$BUILD/sim_$bits.log"
    grep -E '^(RESULT|PASS|FAIL)' "$BUILD/sim_$bits.log" | sed -n '1,20p'
    grep -qx PASS "$BUILD/sim_$bits.log"

    echo "== synth_ice40 $bits bits =="
    timeout 480 yosys -ql "$BUILD/synth_$bits.log" -p "
        read_verilog hw/crypto/bigint_alu.v
        chparam -set MAX_LIMBS $n bigint_alu
        synth_ice40 -top bigint_alu -json $BUILD/core_$bits.json
        check -assert"
    timeout 30 python3 - "$BUILD/core_$bits.json" <<'PYEOF'
import collections, json, sys
with open(sys.argv[1]) as f:
    cells = json.load(f)['modules']['bigint_alu']['cells']
counts = collections.Counter(cell['type'] for cell in cells.values())
lut = counts['SB_LUT4']
ebr = sum(v for k,v in counts.items() if k.startswith('SB_RAM40_4K'))
print(f'bigint_alu: {lut} LUT4, {ebr} EBR')
if not 0 < lut <= 1300 or not 0 < ebr <= 2:
    raise SystemExit('unexpected BigInt resource use')
PYEOF
done
