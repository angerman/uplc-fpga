use crate::{Options, Result};
use std::{
    collections::BTreeMap,
    env, fs,
    io::Read,
    os::unix::fs::PermissionsExt,
    path::Path,
    process::{Command, Stdio},
};

pub fn compile(file: &Path, o: &Options) -> Result<()> {
    let dir = Path::new(o.out.as_deref().ok_or("compile requires --out DIR")?);
    let opts = uplc2rtl::Options {
        name: o.name.clone().unwrap_or_else(|| {
            file.file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .replace('-', "_")
        }),
        clock_mhz: o.clock.unwrap_or(16),
        enable_xip: o.xip,
    };
    let design = uplc2rtl::compile_file(file, &opts)?;
    design.write_to(dir)?;
    println!(
        "Wrote {}_core.v, {}_bx_top.v and {}_manifest.json in {}",
        design.name,
        design.name,
        design.name,
        dir.display()
    );
    if o.synth {
        synth(dir, &design, opts.clock_mhz)?;
    }
    Ok(())
}

fn tool(program: &str, seconds: u32) -> Command {
    let mut cmd = Command::new("timeout");
    cmd.args(["-k", "10", &seconds.to_string(), program])
        .stdin(Stdio::null());
    cmd
}

fn logged(cmd: &mut Command, dir: &Path, log: &str) -> Result<String> {
    let path = dir.join(log);
    let file = fs::File::create(&path)?;
    let status = cmd
        .current_dir(dir)
        .stdout(file.try_clone()?)
        .stderr(file)
        .status()?;
    let report = fs::read_to_string(&path)?;
    if !status.success() {
        let detail = report
            .lines()
            .rev()
            .find(|l| l.contains("ERROR:"))
            .unwrap_or("command failed");
        return Err(format!("{detail} ({status}), see {}", path.display()).into());
    }
    Ok(report)
}

fn synth(dir: &Path, design: &uplc2rtl::Output, mhz: u8) -> Result<()> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()?;
    let bx = root.join("hw/bx");
    let name = &design.name;
    let netlist = format!("{name}.json");
    let asc = format!("{name}.asc");
    let bin = format!("{name}-rtl-bx.bin");
    let hook = root.join("hw/xip/constant_lut.py");
    let use_carry = hook.try_exists()?;
    let mapping = if use_carry { "" } else { "-nocarry " };
    let mut yosys = tool("yosys", 420);
    yosys.args([
        "-p",
        &format!("synth_ice40 {mapping}-top {name}_bx_top -json {netlist}; check -assert"),
    ]);
    let mut sources = Vec::new();
    for entry in fs::read_dir(&bx)? {
        let path = entry?.path();
        if path.extension().is_some_and(|ext| ext == "v") && !path.ends_with("bx_loopback_top.v") {
            sources.push(path);
        }
    }
    sources.sort();
    yosys.args(sources);
    for file in &design.files {
        yosys.arg(root.join(file));
    }
    yosys
        .arg(format!("{name}_core.v"))
        .arg(format!("{name}_bx_top.v"));
    logged(&mut yosys, dir, &format!("{name}.yosys.log"))?;
    let net = fs::read_to_string(dir.join(&netlist))?;
    let lut = net.matches("\"type\": \"SB_LUT4\"").count();
    let ram = net.matches("\"type\": \"SB_RAM40_4K").count();
    println!("{lut} LUT4, {ram} EBR");

    let pins = if design.files.contains(&"hw/xip/crypto_xip_coproc.v") {
        "pins_xip.pcf"
    } else {
        "pins.pcf"
    };
    let mut pnr = tool("nextpnr-ice40", 600);
    pnr.args(["--lp8k", "--package", "cm81", "--pcf"])
        .arg(bx.join(pins))
        .arg("--pre-pack")
        .arg(bx.join("clocks.py"))
        .args([
            "--freq",
            &mhz.to_string(),
            "--json",
            &netlist,
            "--asc",
            &asc,
        ]);
    if use_carry {
        pnr.arg("--pre-place").arg(hook);
    }
    if mhz == 48 {
        // clocks.py assigns 16 MHz to "clk", which is also the net name
        // retained by Yosys when the engine shares the 48 MHz USB PLL.
        pnr.arg("--pre-place")
            .arg(Path::new(env!("CARGO_MANIFEST_DIR")).join("clock48.py"));
    }
    let report = logged(&mut pnr, dir, &format!("{name}.pnr.log"))?;
    check_timing(&report)?;
    let timing = logged(
        tool("icetime", 180).args(["-d", "lp8k", &asc]),
        dir,
        &format!("{name}.tim"),
    )?;
    let estimate = timing
        .lines()
        .find(|l| l.contains("Timing estimate"))
        .ok_or("missing IceTime estimate")?;
    println!("{estimate}");
    let fmax: f64 = estimate
        .split_once('(')
        .and_then(|(_, s)| s.split_whitespace().next())
        .ok_or("invalid IceTime estimate")?
        .parse()?;
    if !fmax.is_finite() || fmax < f64::from(mhz) {
        return Err(format!("IceTime estimate below the {mhz} MHz core target").into());
    }
    let tmp = format!("{bin}.tmp");
    let packed = logged(
        tool("icepack", 90).args(["-s", &asc, &tmp]),
        dir,
        &format!("{name}.pack.log"),
    )
    .and_then(|_| Ok(fs::rename(dir.join(&tmp), dir.join(&bin))?));
    if let Err(err) = packed {
        let _ = fs::remove_file(dir.join(tmp));
        return Err(err);
    }
    println!("Wrote {}", dir.join(bin).display());
    Ok(())
}

// nextpnr prints both placement and routing estimates. Keep the final
// verdict for each domain, including FAIL lines logged as warnings/errors.
fn check_timing(report: &str) -> Result<()> {
    let mut clocks = BTreeMap::new();
    for line in report.lines() {
        if let Some((_, entry)) = line.split_once("Max frequency for clock ") {
            let (clock, speed) = entry
                .rsplit_once(": ")
                .ok_or("invalid nextpnr clock report")?;
            clocks.insert(clock.trim(), speed);
        }
    }
    if clocks.is_empty() {
        return Err("missing nextpnr clock report".into());
    }
    for (clock, speed) in clocks {
        println!("Fmax {clock}  {speed}");
        if !speed.contains("(PASS at ") {
            return Err(format!("nextpnr timing failed for {clock} at {speed}").into());
        }
    }
    Ok(())
}

#[test]
fn routed_clock_verdicts() {
    let core = "Info: Max frequency for clock 'clk': 24.00 MHz (PASS at 16.00 MHz)";
    let usb = "Info: Max frequency for clock 'usb': 50.00 MHz (PASS at 48.00 MHz)";
    let fail = "Warning: Max frequency for clock 'usb': 47.00 MHz (FAIL at 48.00 MHz)";
    assert!(check_timing(&format!("{fail}\n{core}\n{usb}")).is_ok());
    assert!(check_timing(&format!("{usb}\n{fail}\n{core}")).is_err());
    assert!(check_timing("Info: routing finished").is_err());
    assert!(check_timing("Info: Max frequency for clock 'clk': 55.00 MHz").is_err());
}

fn validate(path: &Path) -> Result<()> {
    let mut file = fs::File::open(path)?;
    let meta = file.metadata()?;
    if !meta.is_file() || !(130_000..=140_000).contains(&meta.len()) {
        return Err("expected an iCE40LP8K bitstream of about 135,100 bytes".into());
    }
    let mut header = [0; 256];
    file.read_exact(&mut header)?;
    if !has_sync(&header) {
        return Err("missing iCE40 sync word 7E AA 99 7E".into());
    }
    Ok(())
}

fn quoted(s: &str) -> String {
    if !s.is_empty()
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._/-".contains(&b))
    {
        s.into()
    } else {
        format!("'{}'", s.replace('\'', "'\\''"))
    }
}

fn find_flash_helper() -> Option<std::path::PathBuf> {
    if let Ok(root) = env::var("UPLC_FPGA_ROOT") {
        let p = Path::new(&root).join("scripts/flash_bx.py");
        if p.is_file() {
            return Some(p);
        }
    }
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let p = root.join("scripts/flash_bx.py");
    if p.is_file() {
        return p.canonicalize().ok().or(Some(p));
    }
    None
}

fn has_exe(name: &str) -> bool {
    env::split_paths(&env::var_os("PATH").unwrap_or_default()).any(|dir| {
        dir.join(name)
            .metadata()
            .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
    })
}

pub fn flash(
    path: &Path,
    port: Option<&str>,
    userdata: Option<&Path>,
    addr: Option<&str>,
    no_boot: bool,
    yes: bool,
) -> Result<()> {
    validate(path)?;
    if let Some(u) = userdata {
        let meta = fs::metadata(u)?;
        if !meta.is_file() || meta.len() == 0 {
            return Err(format!("invalid userdata image: {}", u.display()).into());
        }
    }
    if let Some(a) = addr {
        let parsed = if let Some(hex) = a.strip_prefix("0x").or_else(|| a.strip_prefix("0X")) {
            u32::from_str_radix(hex, 16)
        } else {
            a.parse::<u32>()
        };
        if parsed.is_err() {
            return Err(format!("invalid flash address: {a}").into());
        }
    }
    if addr.is_some() && userdata.is_none() {
        return Err("--addr requires --userdata".into());
    }

    // On macOS, AppleUSBACMControl hangs on /dev/cu.usbmodem* for 1209:2100
    // and upstream tinyprog skips libusb when is_kernel_driver_active(1) is true.
    // Prefer scripts/flash_bx.py (direct libusb interface 1) on macOS or whenever
    // --userdata/--no-boot is requested.
    let use_helper = cfg!(target_os = "macos") || userdata.is_some() || no_boot;
    if use_helper {
        if let Some(helper) = find_flash_helper() {
            let python = if has_exe("python3") {
                "python3"
            } else {
                return Err("python3 not found in PATH".into());
            };
            let helper_s = helper.to_str().ok_or("invalid flash_bx.py path")?;
            let mut args = vec![
                helper_s.to_string(),
                "-p".into(),
                path.to_str().ok_or("invalid bitstream path")?.into(),
            ];
            if let Some(u) = userdata {
                args.push("-u".into());
                args.push(u.to_str().ok_or("invalid userdata path")?.into());
                if let Some(a) = addr {
                    args.push("-a".into());
                    args.push(a.into());
                }
            }
            if let Some(port) = port {
                args.push("-c".into());
                args.push(port.into());
            }
            if no_boot {
                args.push("--no-boot".into());
            }
            println!(
                "{python} {}",
                args.iter().map(|s| quoted(s)).collect::<Vec<_>>().join(" ")
            );
            if yes && !tool(python, 300).args(&args).status()?.success() {
                return Err("flash_bx.py failed".into());
            }
            return Ok(());
        }
    }

    if !has_exe("tinyprog") {
        return Err("tinyprog not found in PATH".into());
    }
    let mut args = vec!["-p", path.to_str().ok_or("invalid bitstream path")?];
    if let Some(port) = port {
        args.extend(["-c", port]);
    }
    println!(
        "tinyprog {}",
        args.iter().map(|s| quoted(s)).collect::<Vec<_>>().join(" ")
    );
    if yes && !tool("tinyprog", 300).args(args).status()?.success() {
        return Err("tinyprog failed".into());
    }
    Ok(())
}

fn has_sync(header: &[u8]) -> bool {
    header.windows(4).any(|w| w == [0x7e, 0xaa, 0x99, 0x7e])
}

#[test]
fn ice40_preamble() {
    assert!(has_sync(&[255, 0, 0x7e, 0xaa, 0x99, 0x7e, 0]));
    assert!(!has_sync(&[0x7e, 0x99, 0xaa, 0x7e]));
    assert!(!has_sync(&[0; 256]));
}
