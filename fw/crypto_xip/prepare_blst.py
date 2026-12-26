"""Prepare a pinned, portable blst subset in the ignored firmware build tree."""
from hashlib import sha256
import os
from pathlib import Path
import re
import tarfile
from io import BytesIO
from urllib.request import urlopen

crate = "blst-0.3.16"
digest = "dcdb4c7013139a150f9fc55d123186dbfaba0d912817466282c73ac49e71fb45"
dest = Path(__file__).resolve().parent / "build" / "blst"
dest.mkdir(parents=True, exist_ok=True)
cargo = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo"))
cache = dest / (crate + ".crate")
for source in [cache, *(cargo / "registry/cache").glob("*/" + cache.name)]:
    if source.is_file() and sha256(source.read_bytes()).hexdigest() == digest:
        data = source.read_bytes()
        break
else:
    with urlopen(f"https://static.crates.io/crates/blst/{cache.name}", timeout=45) as f:
        data = f.read()
if sha256(data).hexdigest() != digest:
    raise SystemExit("blst source digest mismatch")
cache.write_bytes(data)

with tarfile.open(fileobj=BytesIO(data)) as tar:
    for member in tar:
        if not member.isfile() or not member.name.startswith(crate + "/blst/src/"):
            continue
        path = dest / Path(member.name).name
        src = tar.extractfile(member).read().decode()
        if path.name == "vect.h":
            # Use 32-bit limbs also in the native integration test.
            src = src.replace("#if defined(__x86_64__) || defined(__aarch64__)",
                              "#if !defined(__BLST_NO_ASM__) && (defined(__x86_64__) || defined(__aarch64__))")
        if path.name == "hash_to_field.c":
            # Only G1 (2 elements) and G2 (4 elements), 64 bytes each.
            src = src.replace("pseudo_random[len_in_bytes/sizeof(limb_t)]",
                              "pseudo_random[256/sizeof(limb_t)]")
        if path.name == "pairing.c":
            # Only the single-pair entry point is linked.
            src = src.replace("POINTonE2 T[n];", "POINTonE2 T[1];")
            src = src.replace("POINTonE1_affine Px2[n];", "POINTonE1_affine Px2[1];")
        if path.name == "no_asm.h":
            # Fixed scratch bounds for portable arithmetic. Keep the active
            # lengths for copies and zeroing operations.
            src = src.replace("sizeof(tmp)-sizeof(limb_t)", "n*sizeof(limb_t)")
            src = re.sub(r"sizeof\((?:tmp|ret_|[ab]_?)\)", "n*sizeof(limb_t)", src)
            src = re.sub(r"sizeof\([uv]\)", "2*n*sizeof(limb_t)", src)
            lines = src.splitlines(True)
            for i, line in enumerate(lines):
                if line.lstrip().startswith("limb_t ") and "=" not in line:
                    lines[i] = re.sub(r"\[(2\*)?n(\+1)?\]",
                        lambda m: m[0].replace("n", "24"), line)
            src = "".join(lines)
        path.write_text(src)
