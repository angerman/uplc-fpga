#!/usr/bin/env python3
"""Generate CEK simulation vectors on stdout.

Run from the repo root:
    python3 -B hw/cek/sim/vectors.py > hw/cek/build/vectors

The simulator (sim_cek_tb.cpp) reads this file via stdin.  Format
(whitespace-separated tokens, one record per test):

    CEKV1 <max_cycles> <num_tests>
    TEST <name> <exp_status> <exp_val_type> <exp_i64> <exp_val_bytes_hex|->
         <ref_steps|-1> <repeat_without_reload 0|1>
    IMG <img_hex>
    ARGS <arg_block_len> <arg_block_hex|->
    END

exp_status / exp_val_type are PROTOCOL.md section 3.3 codes.  For
VAL_BIGINT (0x07) and VAL_BYTESTRING (0x04), exp_val_bytes is the exact
expected byte string (minimal signed little-endian for bigint) carried
in the trailing result bytes; exp_i64 is 0 there.  For all other types
the byte string is empty (val_len must be 0) and exp_i64 is the exact
full 64-bit result (value, bool 0/1, constr tag, or unsupported
builtin tag).  ref_steps is checked by the simulator only for
successful (STATUS_OK) cases; -1 means unchecked.
"""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests" / "golden"))

import ref_cek  # noqa: E402  (decode_flat, encode_uplc_img, parse_uplc)

MAX_CYCLES = 100_000_000

STATUS = {
    "ok": 0x00,
    "eval": 0x01,
    "type": 0x02,
    "div_zero": 0x03,
    "oom": 0x04,
    "bad_prog": 0x05,
    "unsupported": 0x06,
    "bad_args": 0x07,
}

VAL_NONE = 0x00
VAL_INT64 = 0x01
VAL_BOOL = 0x02
VAL_UNIT = 0x03
VAL_BYTESTRING = 0x04
VAL_CONSTR = 0x05
VAL_OPAQUE = 0x06
VAL_BIGINT = 0x07

I64_MIN = -(1 << 63)
I64_MAX = (1 << 63) - 1


def minimal_le(v: int) -> bytes:
    """Minimal signed two's-complement little-endian encoding (>= 1 byte)."""
    n = 1
    while not (-(1 << (8 * n - 1)) <= v < (1 << (8 * n - 1))):
        n += 1
    return v.to_bytes(n, byteorder="little", signed=True)


def expected_fields(exp: dict):
    """(status, val_type, val_i64, val_bytes) for a manifest expected block."""
    code = STATUS[exp["status"]] if exp["status"] == "ok" else STATUS[exp["code"]]
    if code != 0x00:
        # STATUS_ERR_UNSUPPORTED carries the offending builtin tag in val_i64.
        return code, VAL_NONE, int(exp.get("builtin", 0)), b""
    ty = exp["type"]
    if ty == "integer":
        v = int(exp["value"])
        if I64_MIN <= v <= I64_MAX:
            return code, VAL_INT64, v, b""
        return code, VAL_BIGINT, 0, minimal_le(v)
    if ty == "bool":
        return code, VAL_BOOL, 1 if exp["value"] else 0, b""
    if ty == "unit":
        return code, VAL_UNIT, 0, b""
    if ty == "bytestring":
        return code, VAL_BYTESTRING, 0, bytes.fromhex(exp["value"] or "")
    if ty == "constr":
        return code, VAL_CONSTR, int(exp["tag"]), b""
    return code, VAL_OPAQUE, 0, b""


def args_block(args) -> bytes:
    """PROTOCOL.md section 3.2 typed CMD_EXEC argument block (LEN==0 if argc==0)."""
    if not args:
        return b""
    out = bytearray([0x00, len(args)])
    for a in args:
        ty = a["type"]
        if ty == "int":
            out.append(0x01)
            out.extend(struct.pack("<q", int(a["value"])))
        elif ty == "bool":
            out.append(0x02)
            out.append(1 if a["value"] else 0)
        elif ty == "unit":
            out.append(0x03)
        elif ty == "bool":
            out.extend([2, int(a["value"])])
        elif ty == "unit":
            out.append(3)
        elif ty == "bs":
            raw = bytes.fromhex(a["value"] or "")
            out.append(0x04)
            out.extend(struct.pack("<H", len(raw)))
            out.extend(raw)
        else:
            raise ValueError(f"unsupported arg type {ty!r}")
    return bytes(out)


def img_of_flat(flat_rel: str, img_bytes_expected=None) -> bytes:
    prog = ref_cek.decode_flat((ROOT / flat_rel).read_bytes())
    img = ref_cek.encode_uplc_img(prog)
    if img_bytes_expected is not None:
        assert len(img) == img_bytes_expected, (
            f"{flat_rel}: img {len(img)}B != manifest {img_bytes_expected}B")
    return img


def emit(out, name, img, args, exp, ref_steps, repeat):
    status, val_type, val_i64, val_bytes = exp
    name = "".join(c if not c.isspace() else "_" for c in name)
    out.append(
        f"TEST {name} {status} {val_type} {val_i64} "
        f"{val_bytes.hex() if val_bytes else '-'} {ref_steps} {repeat}")
    out.append(f"IMG {img.hex()}")
    blk = args if isinstance(args, bytes) else args_block(args)
    out.append(f"ARGS {len(blk)} {blk.hex() if blk else '-'}")
    out.append("END")


def main() -> int:
    manifest = json.loads((ROOT / "tests" / "golden" / "manifest.json").read_text())
    closed = manifest["closed"]
    contracts = manifest["contracts"]
    n_cases = sum(len(c["cases"]) for c in contracts)
    assert len(closed) == 22, f"expected 22 closed cases, got {len(closed)}"
    assert n_cases == 27, f"expected 27 contract cases, got {n_cases}"

    lines = []

    for e in closed:
        img = img_of_flat(e["flat"], e.get("img_bytes"))
        exp = expected_fields(e["expected"])
        steps = e.get("ref_steps", -1) if exp[0] == 0 else -1
        emit(lines, e["name"], img, [], exp, steps, repeat=0)

    for c in contracts:
        img = img_of_flat(c["flat"], c.get("img_bytes"))
        for case in c["cases"]:
            exp = expected_fields(case["expected"])
            steps = case.get("ref_steps", -1) if exp[0] == 0 else -1
            # Repeat each contract exec once with no reload in between.
            emit(lines, f"{c['name']}:{case['case']}", img,
                 case["args"], exp, steps, repeat=1)

    def img_of_src(src: str) -> bytes:
        return ref_cek.encode_uplc_img(ref_cek.parse_uplc(src))

    # Small independent probes for paths absent from the closed examples.
    def probe(name, term, *, exact=None):
        prog = ref_cek.parse_uplc(f"(program 1.1.0 {term})")
        try:
            val, steps = ref_cek.eval_cek(prog)
            exp = expected_fields(ref_cek.format_result(val))
        except ref_cek.CekError as err:
            exp, steps = (STATUS[err.code], VAL_NONE, 0, b""), -1
        if exact is not None:
            assert exp == (0, VAL_BYTESTRING, 0, exact), (name, exp)
        emit(lines, name, ref_cek.encode_uplc_img(prog), [], exp, steps, 0)

    def type_error(name, term):
        # The reference CEK does not check mkCons element types.
        emit(lines, name, img_of_src(f"(program 1.1.0 {term})"), [],
             (STATUS["type"], VAL_NONE, 0, b""), -1, 0)

    probe("length_bytes", "[(builtin lengthOfByteString) (con bytestring #41)]")
    probe("trace_string", '[(force (builtin trace)) (con string "ok") (con integer 7)]')
    probe("trace_bytes", "[(force (builtin trace)) (con bytestring #6f6b) (con integer 7)]")
    for op in ("lengthOfByteString", "sha2_256", "blake2b_224", "blake2b_256", "bData"):
        probe(op + "_string", f'[(builtin {op}) (con string "A")]')
    for op in ("appendByteString", "equalsByteString", "lessThanByteString", "lessThanEqualsByteString"):
        for position, args in enumerate(('(con string "A") (con bytestring #41)',
                                         '(con bytestring #41) (con string "A")')):
            probe(f"{op}_string_{position}", f"[(builtin {op}) {args}]")
    probe("index_string", '[(builtin indexByteString) (con string "A") (con integer 0)]')
    probe("slice_string", '[(builtin sliceByteString) (con integer 0) (con integer 1) (con string "A")]')
    probe("consByteString_string", '[(builtin consByteString) (con integer 1) (con string "A")]')
    probe("force_string", '(force (con string "A"))')
    for ty, item in (("integer", "1"), ("bytestring", "#41"), ("string", '"A"'),
                     ("unit", "()"), ("bool", "True"), ("(list integer)", "[1]"),
                     ("(pair integer bool)", "(1, True)"), ("data", "(I 1)")):
        xs = f"(con (list {ty}) [{item}])"
        probe("cons_" + ty, f"[(force (builtin mkCons)) (con {ty} {item}) {xs}]")
        wrong = "(con bool True)" if ty == "integer" else "(con integer 1)"
        type_error("wrong_cons_" + ty, f"[(force (builtin mkCons)) {wrong} {xs}]")
    for name, xs in (("tail", "[(force (builtin tailList)) (con (list integer) [1, 2])]"),
                     ("nil_data", "[(builtin mkNilData) (con unit ())]"),
                     ("nil_pair", "[(builtin mkNilPairData) (con unit ())]")):
        type_error("wrong_" + name, f"[(force (builtin mkCons)) (con bool True) {xs}]")
    type_error("wrong_after_cons", "[(force (builtin mkCons)) (con integer 1) "
               "[(force (builtin mkCons)) (con bool True) (con (list bool) [])]]")

    probe("cons_nil_data", "[(force (builtin headList)) [(force (builtin mkCons)) "
          "(con data (I 4)) [(builtin mkNilData) (con unit ())]]]")
    probe("cons_tail_bool", "[(force (builtin headList)) [(force (builtin mkCons)) "
          "(con bool True) [(force (builtin tailList)) (con (list bool) [False])]]]")
    type_error("list_data_wrong_nil", "[(builtin listData) (con (list integer) [])]")
    type_error("map_wrong_pair", "[(builtin mapData) (con (list (pair integer bool)) [(1, True)])]")

    # One execution per stress case. Strict application forces each comparison
    # and the transient lists force GC while the outer calls are still live.
    for label, fmt in (("list", "(List [(I {})])"),
                       ("constr", "(Constr 1 [(List [(Constr 2 [(I {})])])])")):
        body = f"[(builtin equalsData) (con data {fmt.format(1)}) (con data {fmt.format(2)})]"
        chain = "[f " * 65 + "(con unit ())" + "]" * 65
        probe("unequal_65_" + label, f"[(lam f {chain}) (lam ignored {body})]")

    for op in ("divideInteger", "modInteger", "quotientInteger", "remainderInteger"):
        for bits in (64, 512):
            low = -(1 << (bits - 1))
            high = -low - 1
            for idx, (a, b) in enumerate(((low, 3), (high, -3), (low, -1), (high, low))):
                name = f"{op}_{bits}_{idx}"
                prog = ref_cek.parse_uplc(f"(program 1.1.0 [(builtin {op}) (con integer {a}) (con integer {b})])")
                val, steps = ref_cek.eval_cek(prog)
                exp = expected_fields(ref_cek.format_result(val))
                if bits == 512 and val.const.val > high:
                    exp, steps = (STATUS["oom"], VAL_NONE, 0, b""), -1
                if bits == 512:
                    # The reference encoder pads -2**511 to 65 bytes. Supply
                    # exact signed 64-byte CK_BIGINT operands, including MIN.
                    words = (0x70000000 | ref_cek.BUILTIN_TO_TAG[op], 0x4b040000,
                             0x30001000, 0x4b040040, 0x30003002)
                    img = struct.pack("<4s6H5I", b"UIMG", 1, 4, 5, 0, 0, 128, *words)
                    img += b"".join(x.to_bytes(64, "little", signed=True) for x in (a, b))
                else:
                    img = ref_cek.encode_uplc_img(prog)
                emit(lines, name, img, [], exp, steps, 0)

    for value in [-1, -(2**63), -(2**190), 2**255, 2**510 + 1]:
        probe(f"int_{value.bit_length()}", f"(con integer {value})")
    probe("carry", f"[(builtin addInteger) (con integer {2**255-1}) (con integer 1)]")
    probe("borrow", f"[(builtin subtractInteger) (con integer {-2**255}) (con integer 1)]")
    probe("product", f"[(builtin multiplyInteger) (con integer {-2**159+3}) (con integer {2**90+1})]")
    probe("index_oob", "[(builtin indexByteString) (con bytestring #ab) (con integer 1)]")
    for x in [-1, 256]:
        probe(f"cons_bad_{x}", f"[(builtin consByteString) (con integer {x}) (con bytestring #)]")
    probe("negative_start", "[(builtin sliceByteString) (con integer -5) (con integer 2) (con bytestring #abcdef)]")
    probe("prefix", "[(builtin lessThanByteString) (con bytestring #ff) (con bytestring #ff00)]")
    probe("case_order", "(case (constr 0 (con integer 11) (con integer 5)) (builtin subtractInteger))")
    probe("case_oob", "(case (constr 2) (con unit ()))")
    probe("overforce", "(force (force (builtin ifThenElse)))")
    probe("unforced", "[(builtin ifThenElse) (con bool True)]")
    probe("empty_head", "[(force (builtin headList)) (con (list integer) [])]")
    probe("choose_list", "[(force (force (builtin chooseList))) (con (list integer) []) (con bool True) (con bool False)]")
    probe("trace", '[(force (builtin trace)) (con string "debug") (con integer 17)]')
    probe("sha_empty", "[(builtin sha2_256) (con bytestring #)]")
    probe("blake224", f"[(builtin blake2b_224) (con bytestring #{'ab'*129})]")
    probe("big_bytes", f"[(builtin appendByteString) (con bytestring #{'ab'*150}) (con bytestring #{'cd'*106})]")
    for op, sizes in (("sha2_256", [55, 56, 64]), ("blake2b_224", [0, 127, 128]),
                      ("blake2b_256", [0, 127, 128, 129])):
        for n in sizes:
            probe(f"{op}_{n}", f"[(builtin {op}) (con bytestring #{bytes(range(n)).hex()})]")
    probe("list_single", "[(builtin serialiseData) (con data (List [(I 4)]))]", exact=bytes.fromhex("9f04ff"))
    probe("list_empty", "[(builtin serialiseData) (con data (List []))]", exact=bytes.fromhex("80"))
    payload = bytes(range(64))
    for n, exact in ((64, b"\x58\x40" + payload),
                     (65, b"\x5f\x58\x40" + payload + b"\x41\x40\xff"),
                     (128, None), (129, None)):
        probe(f"cbor_bytes_{n}", f"[(builtin serialiseData) (con data (B #{bytes(range(n)).hex()}))]", exact=exact)
    for tag in [0, 6, 7, 127]:
        probe(f"empty_{tag}", f"[(builtin serialiseData) (con data (Constr {tag} []))]")
    data = "(Constr 7 [(List [(I -24), (I -25), (I 65536), (I 4294967297)]), (B #00aa)])"
    probe("nested_cbor", f"[(builtin serialiseData) (con data {data})]")
    probe("equal_nested", f"[(builtin equalsData) (con data {data}) (con data {data})]")
    probe("unequal", "[(builtin equalsData) (con data (I 0)) (con data (B #00))]")
    probe("choose_data", "[(force (builtin chooseData)) (con data (I 5)) " +
          " ".join(f"(con integer {i})" for i in range(5)) + "]")
    probe("list_data", "[(builtin serialiseData) [(builtin listData) [(builtin unListData) (con data (List [(I 4)]))]]]")
    pair = "[(builtin mkPairData) (con data (I -4)) (con data (B #beef))]"
    mp = f"[(builtin mapData) [(force (builtin mkCons)) {pair} [(builtin mkNilPairData) (con unit ())]]]"
    probe("roundtrip_map", f"[(builtin serialiseData) [(builtin mapData) [(builtin unMapData) {mp}]]]")
    const_map = ref_cek.DataMap(((ref_cek.DataI(-4), ref_cek.DataB(b'\xbe\xef')),))
    prog = ref_cek.Program((1, 1, 0), ref_cek.TApply(ref_cek.TBuiltin("serialiseData"),
                                                   ref_cek.TConst(ref_cek.ConstData(const_map))))
    val, steps = ref_cek.eval_cek(prog)
    exp = expected_fields(ref_cek.format_result(val))
    assert exp == (0, VAL_BYTESTRING, 0, bytes.fromhex("a12342beef"))
    emit(lines, "map_const", ref_cek.encode_uplc_img(prog), [], exp, steps, 0)

    def bad_nodes(label, *nodes, root=None):
        if root is None:
            root = len(nodes) - 1
        img = struct.pack("<4s6H", b"UIMG", 1, root, len(nodes), 0, 0, 0)
        img += struct.pack(f"<{len(nodes)}I", *nodes)
        emit(lines, "bad_" + label, img, [], (STATUS["bad_prog"], VAL_NONE, 0, b""), -1, 0)

    bad_nodes("review_list", 0x4a000001, 0x42000000, root=0)
    bad_nodes("pair_term", 0x60000000, 0x44000000)
    bad_nodes("pair_cycle", 0x44001001, 0x44000000)
    bad_nodes("cons_self", 0x46000000)
    bad_nodes("cons_tail", 0x42000000, 0x46000000)
    bad_nodes("cons_head", 0x45000003, 0x60000000, 0x46000001)
    bad_nodes("cons_type", 0x45000007, 0x42000000, 0x46000001)
    bad_nodes("nil_tag", 0x45000008)
    bad_nodes("constr_unit", 0x42000000, 0x49000000)
    bad_nodes("constr_list", 0x45000003, 0x42000000, 0x46000001, 0x49000002)
    bad_nodes("map_data", 0x45000007, 0x4c000000)
    bad_nodes("map_pair", 0x45000006, 0x42000000, 0x48000000, 0x44002001, 0x46000003, 0x4c000004)
    bad_nodes("map_bad_tail", 0x45000006, 0x42000000, 0x48000000, 0x44001002,
              0x46000003, 0x44002002, 0x46004005, 0x4c000006)
    bad_nodes("string_pool", 0x4d001000)
    bad_nodes("unused_list", 0x42000000, 0x4a000000, root=0)
    identity = img_of_src("(program 1.0.0 (lam x x))")
    for ty, val, result in [("bool", True, (0, 2, 1, b"")), ("unit", None, (0, 3, 0, b""))]:
        emit(lines, "arg_" + ty, identity, [{"type": ty, "value": val}], result, 7, 0)
    for payload in ["00", "0100", "0011", "000100", "00010202", "000104020001", "0000aa"]:
        emit(lines, "bad_args_" + payload, identity, bytes.fromhex(payload), (7, 0, 0, b""), -1, 0)
    for label, pos, value in [("version", 4, 2), ("root", 6, 2), ("node", 20, 3)]:
        corrupt = bytearray(identity)
        corrupt[pos] = value
        emit(lines, "bad_" + label, corrupt, [], (5, 0, 0, b""), -1, 0)
    emit(lines, "truncated", identity[:-1], [], (5, 0, 0, b""), -1, 0)
    for tag in [19, 21, 22, *range(52, 72), *range(224, 229), 255]:
        raw = bytearray(img_of_src("(program 1.0.0 (builtin addInteger))"))
        raw[16] = tag
        emit(lines, "unsupported_" + str(tag), raw, [], (6, 0, tag, b""), -1, 0)


    # Bad UPLC-IMG magic: first magic byte flipped -> STATUS_ERR_BAD_PROG.
    bad = bytearray(img_of_flat(closed[0]["flat"], closed[0].get("img_bytes")))
    bad[0] ^= 0xFF
    emit(lines, "neg_bad_magic", bytes(bad), [],
         (STATUS["bad_prog"], VAL_NONE, 0, b""), -1, repeat=0)

    # ripemd_160 (tag 86) is fail-closed unsupported: val_i64 must hold 86.
    ripemd = img_of_src(
        "(program 1.1.0 [(builtin ripemd_160) (con bytestring #616263)])")
    emit(lines, "neg_ripemd86_unsupported", ripemd, [],
         (STATUS["unsupported"], VAL_NONE, 86, b""), -1, repeat=0)

    # Division by zero -> STATUS_ERR_DIV_ZERO.
    divzero = img_of_src(
        "(program 1.1.0 [(builtin divideInteger) (con integer 1) (con integer 0)])")
    emit(lines, "neg_divzero", divzero, [],
         (STATUS["div_zero"], VAL_NONE, 0, b""), -1, repeat=0)

    # Self-replicating term growing the live heap -> STATUS_ERR_OOM.
    oom = img_of_src(
        "(program 1.1.0 [[(lam x (lam xs [[x x] [(force (builtin mkCons)) "
        "(con integer 1) xs]])) (lam x (lam xs [[x x] "
        "[(force (builtin mkCons)) (con integer 1) xs]]))] "
        "(con (list integer) [])])")
    emit(lines, "neg_heap_oom", oom, [],
         (STATUS["oom"], VAL_NONE, 0, b""), -1, repeat=0)

    sys.stdout.write(f"CEKV1 {MAX_CYCLES} {len(lines) // 4}\n")
    sys.stdout.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
