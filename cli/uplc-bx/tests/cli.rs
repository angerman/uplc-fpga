//! Exercise the shipped executable. Simulator builds are mandatory, shared by
//! the wire tests, and kept under this crate even when invoked from the root.
use std::{fs, path::PathBuf, process::Command, sync::OnceLock};

const CLI: &str = env!("CARGO_BIN_EXE_uplc-bx");
const CEK: &str = "build/sim/sim_cek_bx";
const FIB: &str = "build/sim/sim_fib_rtl";
const VESTING: &str = "build/sim/sim_vesting_rtl";

fn simulators() {
    static READY: OnceLock<()> = OnceLock::new();
    READY.get_or_init(|| {
        assert!(Command::new("timeout")
            .args(["1200", "bash", "sim/build_sims.sh", "--inside", CLI])
            .status()
            .unwrap()
            .success());
    });
}

fn cli(args: &[&str], exit: i32) -> String {
    let out = Command::new("timeout")
        .args(["90", CLI])
        .args(args)
        .output()
        .unwrap();
    let stdout = String::from_utf8(out.stdout).unwrap();
    assert_eq!(
        out.status.code(),
        Some(exit),
        "{args:?} {stdout} {}",
        String::from_utf8_lossy(&out.stderr)
    );
    stdout
}

fn scratch(name: &str) -> PathBuf {
    let path = PathBuf::from(format!("build/test-{}-{name}", std::process::id()));
    fs::create_dir_all(&path).unwrap();
    path
}

#[test]
fn info_ping_reset() {
    simulators();
    for (sim, design) in [(CEK, "CEK-BX"), (FIB, "RTL-BX"), (VESTING, "RTL-BX")] {
        let info = cli(&["info", "--sim", sim, "--json"], 0);
        assert!(info.contains(&format!(r#""design_id":"{design}""#)));
        assert!(info.contains("\"clk_mhz\":16,"));
        assert_eq!(cli(&["ping", "--sim", sim, "UP echo"], 0), "PONG UP echo\n");
        assert_eq!(cli(&["reset", "--sim", sim], 0), "OK\n");
    }
}

fn run(sim: &str, file: &str, args: &[&str], status: &str, value: &str) -> u64 {
    simulators();
    let mut cmd = vec!["run", file, "--sim", sim, "--json"];
    cmd.extend(args);
    let out = cli(&cmd, if status == "OK" { 0 } else { 2 });
    println!("{sim} {file} {args:?} {out}");
    assert!(out.contains(&format!(r#""status":"{status}","#)), "{out}");
    assert!(out.contains(&format!(r#""value":{value},"#)), "{out}");
    let number = |key: &str| {
        out.split_once(&format!("\"{key}\":"))
            .unwrap()
            .1
            .split([',', '}'])
            .next()
            .unwrap()
    };
    let cycles = number("cycles").parse::<u64>().unwrap();
    assert!(cycles > 0);
    assert_eq!(
        number("silicon_us").parse::<f64>().unwrap(),
        cycles as f64 / 16.
    );
    assert!(number("host_ms").parse::<f64>().unwrap() >= 0.);
    for key in ["steps", "peak_heap", "peak_stack"] {
        let n = number(key).parse::<u32>().unwrap();
        if sim != CEK && key != "steps" {
            assert_eq!(n, 0);
        }
    }
    cycles
}

#[test]
fn cek_programs() {
    for (name, status, value) in [
        ("fib36", "OK", "14930352"),
        ("vesting_accept", "OK", r#""()""#),
        ("vesting_reject_signer", "ERR_EVAL", "null"),
        ("bigint_divmod", "OK", r#""753086421975308642212345678906""#),
        ("plutus_data_ops", "OK", "51"),
        ("crypto_hashes", "OK", "1"),
    ] {
        run(
            CEK,
            &format!("../../examples/{name}.flat"),
            &[],
            status,
            value,
        );
    }
}

#[test]
fn chunked_load_and_unwired_builtin() {
    let dir = scratch("load");
    let path = dir.join("chunked.uplc");
    fs::write(
        &path,
        format!(
            "(program 1.1.0 [(builtin lengthOfByteString) (con bytestring #{})])",
            "aa".repeat(1000)
        ),
    )
    .unwrap();
    run(CEK, path.to_str().unwrap(), &[], "OK", "1000");
    fs::write(&path, "(program 1.1.0 (builtin verifyEd25519Signature))").unwrap();
    run(
        CEK,
        path.to_str().unwrap(),
        &[],
        "UNSUPPORTED_BUILTIN(21)",
        "null",
    );
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn fibonacci_speedup() {
    let fib = |sim| {
        run(
            sim,
            "../../examples/fib_fn.flat",
            &["--args", "int:36"],
            "OK",
            "14930352",
        )
    };
    let cek = fib(CEK);
    let rtl = fib(FIB);
    assert!(rtl <= 45 && cek > 10000 * rtl);
    println!("fib_fn(36) {cek}/{rtl} = {:.2}x", cek as f64 / rtl as f64);
}

#[test]
fn vesting_parity() {
    let beneficiary = format!("bs:{}", "aa".repeat(28));
    let bad = format!("bs:{}", "bb".repeat(28));
    for (signer, time, status, value) in [
        (&beneficiary, 1700000500, "OK", r#""()""#),
        (&bad, 1700000500, "ERR_EVAL", "null"),
        (&beneficiary, 1699999999, "ERR_EVAL", "null"),
    ] {
        let first = format!("{beneficiary},int:1700000000");
        let now = format!("int:{time}");
        let vest = |sim| {
            run(
                sim,
                "../../examples/vesting_validator.flat",
                &["--args", &first, "--args", signer, &now],
                status,
                value,
            )
        };
        let cek = vest(CEK);
        let rtl = vest(VESTING);
        assert!(rtl < 20 && rtl < cek);
        println!(
            "vesting {status} {cek}/{rtl} = {:.2}x",
            cek as f64 / rtl as f64
        );
    }
}

#[test]
fn compile_fibonacci() {
    let dir = scratch("compile");
    cli(
        &[
            "compile",
            "../../examples/fib_fn.uplc",
            "--out",
            dir.to_str().unwrap(),
        ],
        0,
    );
    let manifest = dir.join("fib_fn_manifest.json");
    assert!(Command::new("timeout").args(["10","python3","-c",
        "import sys,json; m=json.load(open(sys.argv[1])); assert (m['module'],m['top'],m['clock_mhz'])==('fib_fn_core','fib_fn_bx_top',16)"])
        .arg(manifest).status().unwrap().success());
    let mut lint = Command::new("timeout");
    lint.args([
        "60",
        "verilator",
        "--lint-only",
        "--top-module",
        "fib_fn_bx_top",
    ])
    .arg(dir.join("fib_fn_core.v"))
    .arg(dir.join("fib_fn_bx_top.v"));
    for f in fs::read_dir("../../hw/bx").unwrap() {
        let path = f.unwrap().path();
        if path.extension().is_some_and(|e| e == "v") {
            lint.arg(path);
        }
    }
    assert!(lint.status().unwrap().success());
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn safe_flash() {
    let dir = scratch("flash");
    let path = dir.join("board.bin");
    let ud = dir.join("crypto_xip.bin");
    let file = path.to_str().unwrap();
    let ud_file = ud.to_str().unwrap();
    let mut image = vec![0xff; 135100];
    fs::write(file, &image).unwrap();
    cli(&["flash", file, "--dry-run"], 1);
    image[4..8].copy_from_slice(&[0x7e, 0xaa, 0x99, 0x7e]);
    fs::write(file, &image[..16]).unwrap();
    cli(&["flash", file, "--dry-run"], 1);
    fs::write(file, &image).unwrap();
    fs::write(ud_file, b"RV32I_XIP_PAYLOAD").unwrap();
    for flag in [vec!["flash", file], vec!["flash", file, "--dry-run"]] {
        let out = cli(&flag, 0);
        if cfg!(target_os = "macos") {
            assert!(out.contains("scripts/flash_bx.py") && out.contains(&format!("-p {file}")), "{out}");
        } else {
            assert_eq!(out, format!("tinyprog -p {file}\n"));
        }
    }
    let with_port = cli(&["flash", file, "--port", "/dev/ttyACM0", "--dry-run"], 0);
    assert!(with_port.contains(&format!("-p {file}")) && with_port.contains("-c /dev/ttyACM0"), "{with_port}");
    let with_ud = cli(
        &[
            "flash",
            file,
            "--userdata",
            ud_file,
            "--addr",
            "0x50000",
            "--dry-run",
        ],
        0,
    );
    assert!(
        with_ud.contains("scripts/flash_bx.py")
            && with_ud.contains(&format!("-p {file}"))
            && with_ud.contains(&format!("-u {ud_file} -a 0x50000")),
        "{with_ud}"
    );
    cli(&["flash", file, "--addr", "0x50000", "--dry-run"], 1);
    cli(&["flash", file, "--dry-run", "--yes"], 1);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn raw_serial_and_timeout() {
    // A real PTY exercises libc termios and poll independently of Verilator.
    let status = Command::new("timeout")
        .args([
            "20",
            "python3",
            "-B",
            "-c",
            r#"
import binascii, os, pty, select, subprocess, sys, termios
m, s = pty.openpty()
port = os.ttyname(s)
text = 'UP\x03\r\n\x11\x13'
def frame(kind):
    data = bytes([kind,len(text),0])+text.encode()
    return b'UP'+data+binascii.crc_hqx(data,65535).to_bytes(2,'little')
def request():
    p = subprocess.Popen([sys.argv[1],'ping','--port',port,text],
                         stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    received = b''
    while len(received) < len(frame(1)):
        assert select.select([m],[],[],3)[0]
        received += os.read(m,512)
    assert received == frame(1)
    return p
before = termios.tcgetattr(s)
p = request()
flags = termios.tcgetattr(s)
assert flags[4:6] == [termios.B115200]*2
assert flags[2] & (termios.CSIZE|termios.PARENB|termios.CSTOPB) == termios.CS8
assert not flags[3] & (termios.ECHO|termios.ICANON|termios.ISIG)
os.write(m,frame(0x81))
assert p.communicate(timeout=3) == (b'PONG '+text.encode()+b'\n',b'')
assert p.returncode == 0
# Ignore the kernel's pending-input flag when checking restoration.
after = termios.tcgetattr(s)
assert before[:3] == after[:3] and before[4:] == after[4:]
assert before[3] & termios.ICANON == after[3] & termios.ICANON
p = request()
_, err = p.communicate(timeout=9)
assert p.returncode == 1 and b'timed out' in err, err
"#,
            CLI,
        ])
        .status()
        .unwrap();
    assert!(status.success());
}

#[test]
fn interleaved_stream() {
    use std::os::unix::fs::PermissionsExt;
    let dir = scratch("stream");
    let peer = dir.join("mock.py");
    let data = dir.join("record");
    fs::write(
        &peer,
        r#"#!/usr/bin/env python3
import binascii, os, select, struct

def frame(cmd, body):
    msg = struct.pack('<BH', cmd, len(body)) + body
    return b'UP' + msg + struct.pack('<H', binascii.crc_hqx(msg, 65535))

def expect(cmd, body):
    wire = frame(cmd, body)
    received = b''
    while len(received) < len(wire):
        part = os.read(0, len(wire) - len(received))
        assert part
        received += part
    assert received == wire

expect(2, b'')
os.write(1, frame(0x82, bytes(16) + bytes([1,16]) + bytes(6) + struct.pack('<I',1026) + bytes(4)))
expect(5, struct.pack('<BBBqBHB', 0,2,1,224,4,1,0xab))
for seq, flags, chunk in [(0,1,b'x'*508), (1,2,b'y')]:
    expect(6, struct.pack('<HBB', seq, flags, 224) + chunk)
    assert not select.select([0], [], [], 0.05)[0]
    os.write(1, frame(0x80, struct.pack('<HH', seq, len(chunk))))
os.write(1, frame(0x85, struct.pack('<BBHqQQ', 0,2,0,1,32,0)))
"#,
    )
    .unwrap();
    fs::set_permissions(&peer, fs::Permissions::from_mode(0o700)).unwrap();
    fs::write(&data, format!("{}y", "x".repeat(508))).unwrap();
    let reply = cli(
        &[
            "run",
            "fixed",
            "--args",
            "int:224,bs:ab",
            "--stream",
            data.to_str().unwrap(),
            "--sim",
            peer.to_str().unwrap(),
            "--json",
        ],
        0,
    );
    assert!(reply.contains(r#""status":"OK","val_type":"BOOL","value":true,"cycles":32"#));
    fs::remove_dir_all(dir).unwrap();
}
