"""Check BLS and PQ stack after fw/crypto_xip/build.sh. Uses Clang -fstack-usage
and llvm-objdump call relocations before the linker relaxes or discards code.
Include the firmware dispatch frame
and count even tail calls as nested frames for a conservative bound.
"""
import collections
from functools import cache
from pathlib import Path
import re
import subprocess
import sys

base = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[3] / "hw/xip/build"
frames = {}
callees = collections.defaultdict(set)
for module in ("bls", "pq", "runtime", "main"):
    for line in (base / f"{module}.su").read_text().splitlines():
        loc, size, mode = line.split("\t")
        frames[loc.split(":")[-1]] = int(size), mode
    dis = subprocess.check_output(["llvm-objdump", "-dr", base / f"{module}.o"],
                                  text=True, timeout=30)
    fn = None
    reloc = set()
    for line in dis.splitlines():
        if line.startswith("Disassembly of section .text."):
            fn = line.split(".text.")[1].rstrip(":")
            reloc = set()
        if "R_RISCV_CALL" in line:
            callees[fn].add(line.split()[-1])
            reloc.add(int(line.split(":")[0], 16) + 4)
        if module != "main" and re.search(r"\b(?:jalr|jr)\s", line):
            assert int(line.split(":")[0], 16) in reloc, (fn, line)


@cache
def depth(fn):
    size, mode = frames[fn]
    assert mode == "static", fn
    n, path = max((depth(child) for child in callees[fn]), default=(0, []))
    return size+n, [fn]+path


symbols = subprocess.check_output(["llvm-nm", "-n", base / "crypto_xip.elf"],
                                  text=True, timeout=30)
addr = {name: int(a, 16) for a, name in re.findall(
    r"^([0-9a-f]+) . (stack_top|bss_end)$", symbols, re.M)}
free = addr["stack_top"]-addr["bss_end"]
used, path = depth("bls")
assert frames["dispatch"][1] == "static"
used += frames["dispatch"][0]
print("BLS direct-call stack bound", used, "bytes of", free, "available")
print(" -> ".join(["dispatch", *path]))
assert used <= free
for name in ("slh_verify", "fn_verify", "ml_verify"):
    assert name in callees["pq_verify"]
    total, path = depth(name)
    total += frames["dispatch"][0] + frames["pq_verify"][0]
    print(name, total, "bytes plus mailbox")
    assert total <= free
    if name == "ml_verify":
        assert total + 1024 <= 6144
