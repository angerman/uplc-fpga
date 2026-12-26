//! Postorder UPLC-IMG v1 serialization. No host evaluation or lowering.
use crate::Result;
use uplc2rtl::ast::{Constant, Data, Integer, Term, Type};

#[derive(Default)]
struct Image {
    nodes: Vec<u32>,
    ints: Vec<i64>,
    aux: Vec<u16>,
    bytes: Vec<u8>,
}

pub fn encode(source: &[u8]) -> Result<Vec<u8>> {
    let program = if source.first() == Some(&1) {
        uplc2rtl::decode(source)?
    } else {
        uplc2rtl::parse(std::str::from_utf8(source)?)?
    };
    let mut img = Image::default();
    let root = img.term(&program.term)?;
    let mut out = b"UIMG".to_vec();
    for n in [
        1,
        root as u16,
        img.nodes.len() as u16,
        img.ints.len() as u16,
        img.aux.len() as u16,
        img.bytes.len() as u16,
    ] {
        out.extend(n.to_le_bytes());
    }
    out.extend(img.nodes.into_iter().flat_map(u32::to_le_bytes));
    out.extend(img.ints.into_iter().flat_map(i64::to_le_bytes));
    out.extend(img.aux.into_iter().flat_map(u16::to_le_bytes));
    out.extend(img.bytes);
    Ok(out)
}

fn element_tag(ty: &Type) -> u32 {
    match ty {
        Type::Integer => 0,
        Type::Bytes => 1,
        Type::String => 2,
        Type::Unit => 3,
        Type::Bool => 4,
        Type::List(_) => 5,
        Type::Pair(..) => 6,
        Type::Data => 7,
    }
}

impl Image {
    fn emit(&mut self, word: u32) -> Result<u32> {
        let i = self.nodes.len();
        if i >= 512 {
            return Err("UPLC-IMG exceeds 512 nodes".into());
        }
        self.nodes.push(word);
        Ok(i as u32)
    }

    fn term(&mut self, t: &Term) -> Result<u32> {
        let word = match t {
            Term::Var(i) if (1..=4095).contains(i) => *i as u32,
            Term::Var(_) => return Err("invalid De Bruijn index".into()),
            Term::Delay(x) => 1 << 28 | self.term(x)?,
            Term::Lam(x) => 2 << 28 | self.term(x)?,
            Term::Apply(f, a) => 3 << 28 | self.term(f)? | self.term(a)? << 12,
            Term::Constant(c) => return self.constant(c),
            Term::Force(x) => 5 << 28 | self.term(x)?,
            Term::Error => 6 << 28,
            Term::Builtin(id) => 7 << 28 | u32::from(*id),
            Term::Constr(tag, fields) => {
                if *tag > 255 || fields.len() > 15 {
                    return Err("UPLC-IMG constructor tag or arity too large".into());
                }
                8 << 28
                    | (*tag as u32) << 20
                    | (fields.len() as u32) << 12
                    | self.refs(fields.iter())?
            }
            Term::Case(scrutinee, branches) => {
                if branches.len() > 255 {
                    return Err("UPLC-IMG exceeds 255 case branches".into());
                }
                9 << 28
                    | (branches.len() as u32) << 16
                    | self.refs(std::iter::once(scrutinee.as_ref()).chain(branches))?
            }
        };
        self.emit(word)
    }

    fn refs<'a>(&mut self, terms: impl Iterator<Item = &'a Term>) -> Result<u32> {
        // Nested constructors and cases allocate their own aux runs first.
        let ids = terms
            .map(|t| self.term(t).map(|id| id as u16))
            .collect::<Result<Vec<_>>>()?;
        let base = self.aux.len();
        if base + ids.len() > 256 {
            return Err("UPLC-IMG exceeds 256 auxiliary references".into());
        }
        self.aux.extend(ids);
        Ok(base as u32)
    }

    fn int(&mut self, n: &Integer) -> Result<u32> {
        if n.0.len() > 8 {
            return Err("Data integer exceeds signed 64 bits".into());
        }
        let mut bytes = [if n.0.last().unwrap() & 0x80 != 0 {
            255
        } else {
            0
        }; 8];
        bytes[..n.0.len()].copy_from_slice(&n.0);
        let x = i64::from_le_bytes(bytes);
        if let Some(i) = self.ints.iter().position(|&v| v == x) {
            return Ok(i as u32);
        }
        if self.ints.len() == 128 {
            return Err("UPLC-IMG exceeds 128 integers".into());
        }
        self.ints.push(x);
        Ok((self.ints.len() - 1) as u32)
    }

    fn blob(&mut self, b: &[u8]) -> Result<u32> {
        let off = self.bytes.len();
        if off + b.len() > 1024 {
            return Err("UPLC-IMG byte pool exceeds 1024 bytes".into());
        }
        self.bytes.extend(b);
        Ok((b.len() as u32) << 12 | off as u32)
    }

    fn list<T>(
        &mut self,
        tag: u32,
        items: &[T],
        head: fn(&mut Self, &T) -> Result<u32>,
    ) -> Result<u32> {
        let mut tail = self.emit(0x4500_0000 | tag)?;
        for item in items.iter().rev() {
            let node = head(self, item)?;
            tail = self.emit(0x4600_0000 | tail << 12 | node)?;
        }
        Ok(tail)
    }

    fn constant(&mut self, c: &Constant) -> Result<u32> {
        let word = match c {
            Constant::Integer(n) if n.0.len() <= 8 => 0x4000_0000 | self.int(n)?,
            Constant::Integer(n) => {
                if n.0.len() > 64 {
                    return Err("UPLC-IMG integer exceeds signed 512 bits".into());
                }
                // Python's bit_length includes the high bit of a negative power
                // of two. Match its extra sign byte when it fits the wire limit.
                let mut bytes = n.0.clone();
                if bytes.len() < 64
                    && bytes.last() == Some(&128)
                    && bytes[..bytes.len() - 1].iter().all(|&b| b == 0)
                {
                    bytes.push(255);
                }
                0x4b00_0000 | self.blob(&bytes)?
            }
            Constant::Bytes(b) => 0x4100_0000 | self.blob(b)?,
            Constant::String(s) => 0x4d00_0000 | self.blob(s.as_bytes())?,
            Constant::Unit => 0x4200_0000,
            Constant::Bool(b) => 0x4300_0000 | u32::from(*b),
            Constant::Pair(a, b) => 0x4400_0000 | self.constant(a)? | self.constant(b)? << 12,
            Constant::List(ty, items) => return self.list(element_tag(ty), items, Self::constant),
            Constant::Data(d) => return self.data(d),
        };
        self.emit(word)
    }

    fn data(&mut self, d: &Data) -> Result<u32> {
        let word = match d {
            Data::I(n) => 0x4700_0000 | self.int(n)?,
            Data::B(b) => 0x4800_0000 | self.blob(b)?,
            Data::Constr(tag, fields) => {
                if *tag > 255 {
                    return Err("Data constructor tag exceeds 255".into());
                }
                0x4900_0000 | (*tag as u32) << 16 | self.list(7, fields, Self::data)?
            }
            Data::List(items) => 0x4a00_0000 | self.list(7, items, Self::data)?,
            Data::Map(entries) => {
                0x4c00_0000
                    | self.list(6, entries, |img, (k, v)| {
                        let key = img.data(k)?;
                        let val = img.data(v)?;
                        img.emit(0x4400_0000 | key | val << 12)
                    })?
            }
        };
        self.emit(word)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    #[test]
    fn string_and_empty_list_tags() {
        let mut img = Image::default();
        img.constant(&Constant::String("é".into())).unwrap();
        assert_eq!(img.nodes, [0x4d00_2000]);
        assert_eq!(img.bytes, "é".as_bytes());
        for (tag, ty) in [
            Type::Integer,
            Type::Bytes,
            Type::String,
            Type::Unit,
            Type::Bool,
            Type::List(Box::new(Type::Integer)),
            Type::Pair(Box::new(Type::Unit), Box::new(Type::Bool)),
            Type::Data,
        ]
        .into_iter()
        .enumerate()
        {
            let id = img.constant(&Constant::List(ty, vec![])).unwrap();
            assert_eq!(img.nodes[id as usize], 0x4500_0000 | tag as u32);
        }
    }

    #[test]
    fn image_limits() {
        let bytes =
            |n| encode(format!("(program 1.1.0 (con bytestring #{}))", "aa".repeat(n)).as_bytes());
        assert!(bytes(1024).is_ok());
        assert!(bytes(1025).is_err());
        assert!(encode(b"(program 1.1.0 (con data (I 9223372036854775808)))").is_err());
        assert!(encode(b"(program 1.1.0 (constr 256))").is_err());
        let huge = format!("(program 1.1.0 (con integer {}))", "9".repeat(156));
        assert!(encode(huge.as_bytes()).is_err());
    }

    #[test]
    fn golden_images() {
        let out = Command::new("timeout")
            .args(["30", "python3"])
            .args([
                "-B",
                "-c",
                r#"
from pathlib import Path
import sys
sys.path.insert(0, '../../tests/golden')
import ref_cek as ref
for path in sorted(Path('../../examples').glob('*.flat')):
    print(path, ref.encode_uplc_img(ref.decode_flat(path.read_bytes())).hex())
m = ref.DataMap(((ref.DataI(-7),ref.DataB(b'abc')),))
p = ref.Program((1,1,0),ref.TConst(ref.ConstData(m)))
print('map', ref.encode_uplc_img(p).hex())
"#,
            ])
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{}",
            String::from_utf8_lossy(&out.stderr)
        );
        let cases = String::from_utf8(out.stdout).unwrap();
        assert!(cases.contains("fib_fn.flat"));
        for line in cases.lines() {
            let (path, hex) = line.split_once(' ').unwrap();
            let image = if path == "map" {
                encode(b"(program 1.1.0 (con data (Map [((I -7), (B #616263))])))").unwrap()
            } else {
                let flat = encode(&std::fs::read(path).unwrap()).unwrap();
                let text = encode(&std::fs::read(path.replace(".flat", ".uplc")).unwrap()).unwrap();
                assert_eq!(flat, text, "{path}");
                flat
            };
            assert_eq!(
                image.iter().map(|b| format!("{b:02x}")).collect::<String>(),
                hex,
                "{path}"
            );
        }
    }
}
