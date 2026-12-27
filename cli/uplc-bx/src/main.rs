mod board;
mod proto;
mod transport;
mod uimg;

use std::{env, fs, path::Path, process::ExitCode, time::Instant};
use transport::Transport;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

const HELP: &str = "Usage:
  uplc-bx ping [--port DEV | --sim BIN] [TEXT]
  uplc-bx info [--port DEV | --sim BIN] [--json]
  uplc-bx reset [--port DEV | --sim BIN]
  uplc-bx run FILE [--args SPEC...] [--stream FILE] [--port DEV | --sim BIN] [--json]
  uplc-bx compile FILE --out DIR [--name NAME] [--clock-mhz 16|48] [--enable-xip] [--synth]
  uplc-bx flash BITSTREAM [--userdata FILE [--addr 0x50000]] [--no-boot] [--port DEV] [--dry-run | --yes]

FILE is raw .flat or UTF-8 .uplc. Fixed RTL runs the program already on the board.
SPEC is int:-42, bs:cafe, bool:true, bool:false or unit. Flash defaults to dry-run.
For --stream, start --args with int:BUILTIN_ID (0..255) followed by bs:MAILBOX.";

#[derive(Default)]
struct Options {
    port: Option<String>,
    sim: Option<String>,
    json: bool,
    args: Vec<String>,
    stream: Option<String>,
    out: Option<String>,
    name: Option<String>,
    clock: Option<u8>,
    xip: bool,
    synth: bool,
    dry_run: bool,
    yes: bool,
    userdata: Option<String>,
    addr: Option<String>,
    no_boot: bool,
}

fn parse(command: &str, input: impl Iterator<Item = String>) -> Result<(Options, Option<String>)> {
    let mut o = Options::default();
    let mut positional = None;
    let mut iter = input.peekable();
    while let Some(s) = iter.next() {
        let mut value = || {
            iter.next()
                .filter(|x| !x.starts_with("--"))
                .ok_or_else(|| format!("missing value for {s}"))
        };
        match (command, s.as_str()) {
            ("ping" | "info" | "reset" | "run" | "flash", "--port") => o.port = Some(value()?),
            ("ping" | "info" | "reset" | "run", "--sim") => o.sim = Some(value()?),
            ("info" | "run", "--json") => o.json = true,
            ("run", "--stream") => o.stream = Some(value()?),
            ("run", "--args") => {
                o.args.push(value()?);
                while iter.peek().is_some_and(|a| !a.starts_with("--")) {
                    o.args.push(iter.next().unwrap());
                }
            }
            ("compile", "--out") => o.out = Some(value()?),
            ("compile", "--clock-mhz") => o.clock = Some(value()?.parse()?),
            ("compile", "--name") => o.name = Some(value()?),
            ("compile", "--enable-xip") => o.xip = true,
            ("compile", "--synth") => o.synth = true,
            ("flash", "--yes") => o.yes = true,
            ("flash", "--dry-run") => o.dry_run = true,
            ("flash", "--userdata") => o.userdata = Some(value()?),
            ("flash", "--addr") => o.addr = Some(value()?),
            ("flash", "--no-boot") => o.no_boot = true,
            ("ping" | "run" | "compile" | "flash", _)
                if !s.starts_with('-') && positional.is_none() =>
            {
                positional = Some(s)
            }
            _ => return Err(format!("unexpected argument {s}\n{HELP}").into()),
        }
    }
    if o.port.is_some() && o.sim.is_some() {
        return Err("--port and --sim are mutually exclusive".into());
    }
    if o.yes && o.dry_run {
        return Err("--yes and --dry-run are mutually exclusive".into());
    }
    Ok((o, positional))
}

fn load(link: &mut Transport, source: &[u8], max: u16) -> Result<()> {
    let image = uimg::encode(source)?;
    if image.len() > max as usize {
        return Err(format!("{}-byte image exceeds device limit of {max}", image.len()).into());
    }
    let mut offset = 0u16;
    for chunk in image.chunks(510) {
        let mut payload = offset.to_le_bytes().to_vec();
        payload.extend(chunk);
        link.request(proto::LOAD, &payload)?;
        offset += chunk.len() as u16;
    }
    Ok(())
}

fn print_info(i: &proto::Info, json: bool) {
    if json {
        // The decoder admits printable ASCII only, so Debug escapes quotes and backslashes.
        println!(
            r#"{{"design_id":{:?},"build_tag":{:?},"proto_ver":1,"clk_mhz":{},"bram_kb":{},"lut_est":{},"max_prog_bytes":{},"caps":{}}}"#,
            i.design_id, i.build_tag, i.clk_mhz, i.bram_kb, i.lut_est, i.max_prog_bytes, i.caps
        );
    } else {
        println!("{}  {}  protocol v1  {} MHz\nBRAM {} KB  LUT4 estimate {}  program limit {} bytes  caps {:#x}",
            i.design_id,i.build_tag,i.clk_mhz,i.bram_kb,i.lut_est,i.max_prog_bytes,i.caps);
    }
}

fn print_result(r: &proto::Evaluation, mhz: u8, ms: f64, json: bool) {
    let us = r.cycles as f64 / f64::from(mhz);
    if json {
        let value = match r.kind {
            "INT64" | "BOOL" | "CONSTR" => r.value.clone(),
            "NONE" => "null".into(),
            _ => format!("{:?}", r.value),
        };
        println!(
            r#"{{"status":"{}","val_type":"{}","value":{},"cycles":{},"clk_mhz":{},"silicon_us":{us:.6},"steps":{},"peak_heap":{},"peak_stack":{},"host_ms":{ms:.6}}}"#,
            r.status, r.kind, value, r.cycles, mhz, r.steps, r.peak_heap, r.peak_stack
        );
    } else {
        if r.status == "OK" {
            println!("{}  {}", r.kind, r.value);
        } else {
            println!("{}", r.status);
        }
        println!("{} cycles at {mhz} MHz  {us:.6} µs silicon  {ms:.3} ms host round trip\nsteps {}  peak_heap {}  peak_stack {}",r.cycles,r.steps,r.peak_heap,r.peak_stack);
    }
}

fn run() -> Result<ExitCode> {
    let mut input = env::args().skip(1);
    let cmd = input.next().unwrap_or_default();
    if matches!(cmd.as_str(), "" | "-h" | "--help") {
        println!("{HELP}");
        return Ok(ExitCode::SUCCESS);
    }
    let (o, pos) = parse(&cmd, input)?;
    let file = || pos.as_deref().map(Path::new).ok_or(HELP);
    let connect = || Transport::open(o.port.as_deref(), o.sim.as_deref());
    match cmd.as_str() {
        "compile" => board::compile(file()?, &o)?,
        "flash" => board::flash(
            file()?,
            o.port.as_deref(),
            o.userdata.as_deref().map(Path::new),
            o.addr.as_deref(),
            o.no_boot,
            o.yes,
        )?,
        "info" => print_info(
            &proto::info(&connect()?.request(proto::INFO, &[])?)?,
            o.json,
        ),
        "reset" => {
            connect()?.request(proto::RESET, &[])?;
            println!("OK");
        }
        "ping" => {
            let text = pos.as_deref().unwrap_or_default();
            connect()?.request(proto::PING, text.as_bytes())?;
            println!("PONG {text}");
        }
        "run" => {
            let path = file()?;
            let args = proto::args(&o.args)?;
            let stream = o.stream.as_ref().map(fs::read).transpose()?;
            let mut link = connect()?;
            let info = proto::info(&link.request(proto::INFO, &[])?)?;
            if info.caps & proto::CAP_LOADABLE != 0 {
                load(&mut link, &fs::read(path)?, info.max_prog_bytes)?;
            }
            let start = Instant::now();
            let reply = match stream {
                Some(bytes) => link.exec_streamed(&args, &bytes)?,
                None => link.request(proto::EXEC, &args)?,
            };
            let ms = start.elapsed().as_secs_f64() * 1000.;
            let result = proto::result(&reply)?;
            print_result(&result, info.clk_mhz, ms, o.json);
            if result.status != "OK" {
                return Ok(ExitCode::from(2));
            }
        }
        _ => return Err(HELP.into()),
    }
    Ok(ExitCode::SUCCESS)
}

fn main() -> ExitCode {
    run().unwrap_or_else(|e| {
        eprintln!("uplc-bx: {e}");
        ExitCode::FAILURE
    })
}
