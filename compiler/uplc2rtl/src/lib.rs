//! Direct, bounded hardware specialization of closed and parameterized UPLC.
pub mod ast;
mod data;
mod flat;
mod text;
pub use flat::decode;
use std::fmt;
pub use text::parse;

#[derive(Debug)]
pub enum CompileError {
    Parse(String),
    UnsupportedConstruct(String),
    UnsupportedBuiltin { name: String, tag: Option<u64> },
    Io(std::io::Error),
}
impl fmt::Display for CompileError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Parse(s) => write!(f, "PARSE_ERROR({s})"),
            Self::UnsupportedConstruct(s) => write!(f, "UNSUPPORTED_CONSTRUCT({s})"),
            Self::UnsupportedBuiltin { name, tag } => write!(
                f,
                "UNSUPPORTED_BUILTIN({name}, tag={})",
                tag.map_or("?".into(), |n| n.to_string())
            ),
            Self::Io(e) => e.fmt(f),
        }
    }
}
impl std::error::Error for CompileError {}
impl From<std::io::Error> for CompileError {
    fn from(e: std::io::Error) -> Self {
        Self::Io(e)
    }
}
pub type Result<T> = std::result::Result<T, CompileError>;
fn bad(s: impl Into<String>) -> CompileError {
    CompileError::Parse(s.into())
}
fn unsupported(s: impl Into<String>) -> CompileError {
    CompileError::UnsupportedConstruct(s.into())
}
fn depth(d: usize) -> Result<()> {
    if d > 128 {
        Err(bad("nesting limit exceeded"))
    } else {
        Ok(())
    }
}
mod devices;
mod lower;
mod rtl;
mod shell;
pub use lower::{Ty, UsedBuiltins};
use std::path::Path;

#[derive(Debug, Clone)]
pub struct Options {
    pub name: String,
    pub clock_mhz: u8,
    pub enable_xip: bool,
}
impl Default for Options {
    fn default() -> Self {
        Self {
            name: "uplc".into(),
            clock_mhz: 16,
            enable_xip: false,
        }
    }
}
#[derive(Debug)]
pub struct Output {
    pub core: String,
    pub top: String,
    pub manifest: String,
    pub params: Vec<Ty>,
    pub result: Option<Ty>,
    pub used: UsedBuiltins,
    pub files: Vec<&'static str>,
    pub name: String,
}
impl Output {
    pub fn write_to(&self, dir: impl AsRef<Path>) -> Result<()> {
        let d = dir.as_ref();
        std::fs::create_dir_all(d)?;
        for (suffix, s) in [
            ("core.v", &self.core),
            ("bx_top.v", &self.top),
            ("manifest.json", &self.manifest),
        ] {
            std::fs::write(d.join(format!("{}_{suffix}", self.name)), s)?
        }
        Ok(())
    }
}
pub fn compile_file(path: impl AsRef<Path>, options: &Options) -> Result<Output> {
    compile_source(std::fs::read(path)?, options)
}
pub fn compile_source(source: impl AsRef<[u8]>, options: &Options) -> Result<Output> {
    let bytes = source.as_ref();
    let program = if bytes.first() == Some(&1) {
        decode(bytes)?
    } else {
        parse(std::str::from_utf8(bytes).map_err(|_| bad("expected UPLC text or Flat"))?)?
    };
    if options.name.is_empty()
        || !options
            .name
            .bytes()
            .enumerate()
            .all(|(i, c)| c == b'_' || c.is_ascii_alphabetic() || i > 0 && c.is_ascii_digit())
    {
        return Err(bad("invalid Verilog module name"));
    }
    if !matches!(options.clock_mhz, 16 | 48) {
        return Err(bad("clock must be 16 or 48 MHz"));
    }
    let circuit = lower::lower(&program.term, options.enable_xip)?;
    rtl::emit(circuit, options)
}
