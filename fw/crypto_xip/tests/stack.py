"""Bound the entire linked RV32I firmware stack after build.sh.

Use Clang's static frame sizes and object call relocations. Count tail calls
as nested frames. Reject unresolved calls and any unaccounted linked function.
"""
import collections
from functools import cache
from pathlib import Path
import re
import subprocess
import sys

base = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[3] / "hw/xip/build"


def inspect(tool, flags, name):
    return subprocess.check_output([tool, flags, base / name], text=True, timeout=30)


symbols = inspect("llvm-readelf", "-sW", "crypto_xip.elf")
linked = {line.split()[-1] for line in symbols.splitlines() if " FUNC " in line}
addr = {name: int(a, 16) for a, name in re.findall(
    r"^\s*\d+: ([0-9a-f]+) .* (mailbox|bss_begin|bss_end|stack_top)$", symbols, re.M)}
assert addr["mailbox"] == 0 and addr["bss_begin"] == 1024
assert 1024 <= addr["bss_end"] < addr["stack_top"] == 8192

# start.S loads sp from stack_top and calls dispatch without allocating a frame.
frames = {"_start": (0, "static")}
callees = collections.defaultdict(set)
for module in ("start", "main", "runtime", "ripemd160", "ed25519", "verify", "pq", "bls"):
    if module != "start":
        for line in (base / f"{module}.su").read_text().splitlines():
            loc, size, mode = line.split("\t")
            name = loc.split(":")[-1]
            assert name not in frames, ("ambiguous frame", name)
            frames[name] = int(size), mode

    dis = inspect("llvm-objdump", "-dr", f"{module}.o")
    fn = None
    for line in dis.splitlines():
        if line.startswith("Disassembly of section "):
            section = line.split()[-1].rstrip(":")
            fn = "_start" if section == ".entry" else section.removeprefix(".text.")
            reloc = set()
            instructions = {}
        if fn != "_start" and fn not in linked:
            continue
        if "R_RISCV_CALL" in line:
            callees[fn].add(line.split()[-1])
            reloc.add(int(line.split(":")[0], 16) + 4)
        ins = re.match(r"\s*([0-9a-f]+): [0-9a-f]{8}\s+(.+)", line)
        if not ins:
            continue
        pc = int(ins[1], 16)
        instructions[pc] = ins[2].split()
        if instructions[pc][0] not in ("jalr", "jr", "jal") or pc in reloc:
            continue
        # The three micro-ecc callbacks load curve->mmod_fast from the
        # sole immutable curve descriptor. Verify both the load and target.
        assert module == "verify" and fn in {
            "double_jacobian_secp256k1", "mod_sqrt_default", "x_side_secp256k1"
        }, (fn, line)
        assert instructions[pc] == ["jalr", "a2"]
        assert instructions[pc-12] in (["lw", "a2,", "0xb8(s0)"], ["lw", "a2,", "0xb8(s1)"])
        assert all(instructions[i][0] in ("addi", "mv") and instructions[i][1] in ("a0,", "a1,")
                   for i in (pc-8, pc-4)), (fn, line)
        callees[fn].add("vli_mmod_fast_secp256k1")

curve = inspect("llvm-objdump", "-r", "verify.o").split(
    "RELOCATION RECORDS FOR [.rodata.curve_secp256k1]:")[1].split("\n\n")[0]
assert re.search(r"^000000b8 R_RISCV_32\s+vli_mmod_fast_secp256k1$", curve, re.M)

visited = set()


@cache
def depth(fn):
    visited.add(fn)
    size, mode = frames[fn]
    assert mode == "static", fn
    n, path = max((depth(child) for child in callees[fn]), default=(0, []))
    return size+n, [fn]+path


used, path = depth("_start")
assert callees["_start"] == {"dispatch"}
assert linked == visited - {"_start"}, linked ^ (visited - {"_start"})
for name in ("bls", "verify", "ripemd160", "slh_verify", "fn_verify", "ml_verify"):
    total = frames["dispatch"][0] + depth(name)[0]
    if name in callees["pq_verify"]:
        total += frames["pq_verify"][0]
    else:
        assert name in callees["dispatch"]
    print(name, total, "bytes including dispatch")
    if name == "ml_verify":
        assert total + 1024 <= 6144
peak = addr["bss_end"] + used
print(" -> ".join(path))
print(f"{len(linked)} linked functions, stack {used}, mailbox 1024, "
      f"BSS {addr['bss_end']-1024}, peak {peak}/8192, spare {8192-peak} bytes")
assert peak < addr["stack_top"]
