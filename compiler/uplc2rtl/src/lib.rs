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
