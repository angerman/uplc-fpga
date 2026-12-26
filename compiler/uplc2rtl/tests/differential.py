"""Build a single Verilator model with a selectable bank of independent DUTs."""
from pathlib import Path
import json
import shutil
import struct
import subprocess
import sys

compiler = Path(sys.argv[1]).resolve()
out = Path("target/differential").resolve()
out.mkdir(parents=True, exist_ok=True)
manifest = json.loads(Path("../../tests/golden/manifest.json").read_text())
cores, files, vectors = [], set(), []

# Re-encode both sides with the independent golden encoder. The Rust
# frontend test additionally compares both ASTs with binder names erased.
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path("../../tests/golden").resolve()))
import ref_cek

for text_path in sorted(Path("../../examples").glob("*.uplc")):
    binary = text_path.with_suffix(".flat").read_bytes()
    assert ref_cek.encode_flat(ref_cek.parse_uplc(text_path.read_text())) == binary, text_path
    assert ref_cek.encode_flat(ref_cek.decode_flat(binary)) == binary, text_path



def envelope(args):
    data = bytearray([0, len(args)])
    for a in args:
        v = a["value"]
        if a["type"] == "int":
            data.extend(struct.pack("<Bq", 1, v))
        elif a["type"] == "bs":
            b = bytes.fromhex(v)
            data.extend(struct.pack("<BH", 4, len(b)) + b)
        else:
            raise ValueError(a)
    return data.hex()


def add(source):
    name = "dut" + str(len(cores))
    subprocess.run([compiler, source, "--out", out, "--name", name], check=True, timeout=20)
    info = json.loads((out / f"{name}_manifest.json").read_text())
    assert info["module"] == name + "_core"
    for dep in info["additional_files"]:
        files.add(Path("tests/sim_stubs") / Path(dep).name)
    cores.append(out / f"{name}_core.v")


def test(name, args, status=0, kind=0, val=0, limit=2000, result="-"):
    vectors.append(f"{len(cores)-1} {name} {args} {status} {kind} {val} {limit} {result}")


def golden(case, fmt):
    e = case["expected"]
    name = case.get("case", case.get("name"))
    limit = 45 if name in ("fib_36", "fib36") else 19 if name.startswith(("vesting", "escrow")) else 2000
    payload = envelope(case["args"]) if "args" in case else "-"
    if e["status"] == "error":
        assert e["code"] == "eval"
        test(f"{name}.{fmt}", payload, 1, limit=limit)
    else:
        test(f"{name}.{fmt}", payload, 0, {"integer": 1, "unit": 3}[e["type"]], e["value"] or 0, limit)


for contract in manifest["contracts"]:
    for fmt in ("uplc", "flat"):
        add(Path("../..") / contract[fmt])
        for case in contract["cases"]:
            golden(case, fmt)
        if contract["name"] == "fib_fn":
            for bad in ("-", "00", "0000", "010101" + "00"*8, "00010200", "00010100", "000101" + "00"*9):
                test("malformed", bad, 7)
            test("overflow", "000101" + struct.pack("<q", 94).hex(), 1)
        if contract["name"] == "vesting_validator":
            args = contract["cases"][0]["args"]
            test("oversize", "0004042100" + "00"*33, 7)
            test("wrong_len", envelope(args)[:8] + "01" + envelope(args)[10:], 7)
            test("after_bad", envelope(args), 0, 3)

for closed in manifest["closed"]:
    if closed["name"] in ("fib36", "constr_case", "delay_force", "signed_divmod", "crypto_hashes"):
        add(Path("../..") / closed["uplc"])
        golden(closed, "uplc")


def extra(body):
    p = out / "case.uplc"
    p.write_text(f"(program 1.1.0 {body})")
    add(p)


for i, op in enumerate(("divideInteger", "modInteger", "quotientInteger", "remainderInteger")):
    extra(f"(lam x (lam y [(builtin {op}) x y]))")
    for a, b in ((-7, 3), (7, -3), (7, 3), (-7, -3), (-6, 3), (0, -1), (1, 0),
                 (-2**63, -1), (-2**63, 1), (2**63-1, -2**63)):
        args = "0002" + struct.pack("<BqBq", 1, a, 1, b).hex()
        if not b:
            test(op, args, 3)
            continue
        q = (abs(a)//abs(b)) * (-1 if a*b < 0 else 1)
        result = (a//b, a % b, q, a - q*b)[i]
        if result > 2**63-1:
            test(op, args, 1)
        else:
            test(op, args, 0, 1, result)
extra("(lam x (force [(force (builtin ifThenElse)) x (delay (con bytestring #ff0003)) (delay (error))]))")
test("bytes", "00010201", 0, 4, result="ff0003")
test("bool", "00010200", 1)
test("bad_bool", "00010202", 7)
extra("[(lam x (con integer 7)) [(builtin divideInteger) (con integer 1) (con integer 0)]]")
test("strict_let", "0000", 3)
for op in ("lessThanInteger", "lessThanEqualsInteger"):
    extra(f"(lam x (lam y [(builtin {op}) y x]))")
    for a, b in ((0, 0), (-1, 0), (2**63-1, -2**63), (-2**63, -2**63), (-2**63, 2**63-1), (257, 254), (256, 257)):
        args = "0002" + struct.pack("<BqBq", 1, a, 1, b).hex()
        test(op, args, 0, 2, int(b < a if op == "lessThanInteger" else b <= a))
extra("(case (constr 3) (con integer 1))")
test("case_miss", "-", 1)

half = "(lam x [f (lam v [[x x] v])])"
z = f"(lam f [{half} {half}])"
zeros = "00" * 33
loop = f"""(lam x [{z} (lam self (lam r [(force (builtin ifThenElse))
    [(builtin equalsByteString) r (con bytestring #{zeros})]
    [(builtin equalsInteger) [(builtin lengthOfByteString) x] (con integer 33)]
    (con bool False)])) x])"""
extra(loop)
program = ref_cek.parse_uplc(f"(program 1.1.0 {loop})")
for name, data, expected in [("loop_truncation", "01" + "00"*32, False), ("loop_equal", zeros, True)]:
    arg = ref_cek.ConstBS(bytes.fromhex(data))
    value, _ = ref_cek.eval_cek(ref_cek.apply_args_to_program(program, [arg]))
    assert value == ref_cek.VConst(ref_cek.ConstBool(expected))
    test(name, envelope([{"type": "bs", "value": data}]), 0, 2, int(expected))
# The wider use can also come from reading r after the equality check.
extra(loop.replace("lengthOfByteString) x", "lengthOfByteString) r"))
test("loop_register_read", "0001042100" + zeros, 0, 2, 1)
extra(f"""[{z} [(lam unused (lam self (lam k k)))
    [(builtin divideInteger) (con integer 1) (con integer 0)]] (error)]""")
test("z_strict", "-", 3)

# A backedge widens r, then a second iteration copies r into s.
extra(f"""[{z} (lam self (lam r (lam s (lam k (force [(force (builtin ifThenElse))
    [(builtin equalsInteger) k (con integer 0)]
    (delay [(force (builtin ifThenElse)) [(builtin equalsInteger) k (con integer 0)]
        s (con bytestring #ff)])
    (delay [self (con bytestring #01{zeros}) r
        [(builtin subtractInteger) k (con integer 1)]])] )))))
    (con bytestring #ff) (con bytestring #) (con integer 2)]""")
test("loop_backedge", "-", 0, 4, result="01" + zeros)

def payload(size):
    return "0002020104" + struct.pack("<H", size).hex() + bytes((i + 1) % 256 for i in range(size)).hex()


for n in (0, 1, 32, 33, 64, 65, 255, 256):
    extra(f"""(lam b (lam x [(force (builtin ifThenElse)) b x
        (con bytestring #{"ab"*n})]))""")
    pattern = bytes(range(1, 256)) + b"\x00"
    test(f"bytes_{n}", payload(n), 0, 4, result=pattern[:n].hex() or "-")
    test(f"oversize_{n}", payload(n + 1), 7)
    test(f"empty_{n}", payload(0), 0, 4)
test("bad_high_byte", "00020201040002", 7)
test("truncated_256", payload(256)[:-2], 7)

# All cores share control and data inputs. Only observe the selected one.
outputs = {"exec_busy": 1, "exec_done": 1, "res_status": 8, "res_val_type": 8,
           "res_val_i64": 64, "res_val_len": 16, "res_steps": 32,
           "res_peak_heap": 16, "res_peak_stack": 16, "res_rd_data": 8}
ports = ["input clk, rst, eng_reset, arg_wr_en, exec_start", "input [7:0] select_dut, arg_wr_data",
         "input [9:0] arg_wr_addr, exec_arg_len", "input [8:0] res_rd_addr"]
ports += [f"output [{width-1}:0] {name}" for name, width in outputs.items()]
rtl = ["module bank(" + ",\n".join(ports) + ");"]
for j, path in enumerate(cores):
    pins = [f".{k}({k})" for k in "clk rst eng_reset arg_wr_data arg_wr_addr exec_arg_len res_rd_addr".split()]
    pins += [".load_wr_en(1'b0)", ".load_wr_addr(16'd0)", ".load_wr_data(8'd0)", ".load_overflow()"]
    pins += [f".{k}({k} && select_dut == {j})" for k in ("exec_start", "arg_wr_en")]
    for key, width in outputs.items():
        rtl.append(f"wire [{width-1}:0] {key}_{j};")
        pins.append(f".{key}({key}_{j})")
    rtl.append(f"{path.stem} u{j} (" + ", ".join(pins) + ");")
for key in outputs:
    rtl.append(f"assign {key} = " + "".join(f"select_dut == {j} ? {key}_{j} : " for j in range(len(cores))) + "0;")
rtl.append("endmodule")
bank = out / "bank.v"
bank.write_text("\n".join(rtl))
(out / "cases.txt").write_text("\n".join(vectors) + "\n")
obj = out / "obj"
subprocess.run(["timeout", "360", "verilator", "--cc", "--exe", "--build", "-j", "3",
                "-MAKEFLAGS", f"CXX={shutil.which('c++')} LINK={shutil.which('c++')}", "--Mdir", obj, "--top-module", "bank", bank, *cores, *sorted(files),
                Path("tests/sim.cpp").resolve()], check=True, stdout=(out / "build.log").open("w"))
subprocess.run(["timeout", "30", obj / "Vbank", out / "cases.txt"], check=True)
