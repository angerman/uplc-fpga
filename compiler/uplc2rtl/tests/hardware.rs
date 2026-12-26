use std::{fs, path::Path, process::Command};
use uplc2rtl::{compile_file, Options};

fn run(cmd: &mut Command) {
    let status = cmd.status().unwrap_or_else(|e| panic!("{cmd:?}: {e}"));
    assert!(status.success(), "{cmd:?} exited with {status}");
}

#[test]
fn differential() {
    run(Command::new("python3").args(["tests/differential.py", env!("CARGO_BIN_EXE_uplc2rtl")]))
}
#[test]
fn ice40() {
    let dir = Path::new("target/synthesis");
    fs::create_dir_all(dir).unwrap();
    for (name, input) in [
        ("fib", "fib_fn"),
        ("vesting", "vesting_validator"),
        ("escrow", "escrow_validator"),
    ] {
        let opts = Options {
            name: name.to_owned(),
            clock_mhz: 48,
            ..Options::default()
        };
        compile_file(format!("../../examples/{input}.uplc"), &opts)
            .unwrap()
            .write_to(dir)
            .unwrap()
    }
    run(Command::new("bash").arg("tests/synth.sh").arg(dir))
}
