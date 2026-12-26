use std::{env, path::PathBuf};
use uplc2rtl::{compile_file, Options};
const HELP:&str="uplc2rtl <input.uplc|input.flat> --out <dir> [--name <modname>] [--clock-mhz <16|48>] [--enable-xip]";
fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = env::args().skip(1);
    let path = args.next().ok_or(HELP)?;
    if path == "--help" || path == "-h" {
        println!("{HELP}");
        return Ok(());
    }
    let path = PathBuf::from(path);
    let mut opts = Options {
        name: path
            .file_stem()
            .ok_or(HELP)?
            .to_string_lossy()
            .replace('-', "_"),
        ..Options::default()
    };
    let mut out = None;
    while let Some(flag) = args.next() {
        match flag.as_str() {
            "--name" => opts.name = args.next().ok_or(HELP)?,
            "--out" => out = Some(args.next().ok_or(HELP)?),
            "--clock-mhz" => opts.clock_mhz = args.next().ok_or(HELP)?.parse()?,
            "--enable-xip" => opts.enable_xip = true,
            _ => return Err(HELP.into()),
        }
    }
    let dir = out.ok_or(HELP)?;
    compile_file(path, &opts)?.write_to(dir)?;
    Ok(())
}
fn main() {
    if let Err(e) = run() {
        eprintln!("uplc2rtl: {e}");
        std::process::exit(1)
    }
}
