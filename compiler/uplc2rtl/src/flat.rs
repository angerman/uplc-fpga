use crate::{ast::*, bad, depth, Result};

pub fn decode(bytes: &[u8]) -> Result<Program> {
    let mut r = Reader {
        bytes,
        pos: 0,
        v11: false,
    };
    let version = (r.nat()?, r.nat()?, r.nat()?);
    if !matches!(version, (1, 0 | 1, 0)) {
        return Err(bad("unsupported Flat version"));
    }
    r.v11 = version.1 == 1;
    let term = r.term(0, 0)?;
    r.filler()?;
    if r.pos / 8 != bytes.len() {
        return Err(bad("trailing Flat data"));
    }
    Ok(Program { version, term })
}
struct Reader<'a> {
    bytes: &'a [u8],
    pos: usize,
    v11: bool,
}
impl Reader<'_> {
    fn bits(&mut self, n: usize) -> Result<u8> {
        let mut x = 0;
        for _ in 0..n {
            let b = self
                .bytes
                .get(self.pos / 8)
                .ok_or_else(|| bad(format!("truncated Flat at bit {}", self.pos)))?;
            x = (x << 1) | ((b >> (7 - self.pos % 8)) & 1);
            self.pos += 1;
        }
        Ok(x)
    }
    fn nat(&mut self) -> Result<u64> {
        let mut x = 0;
        for shift in (0..64).step_by(7) {
            let b = self.bits(8)?;
            if shift == 63 && b > 1 {
                break;
            }
            x |= u64::from(b & 127) << shift;
            if b < 128 {
                return Ok(x);
            }
        }
        Err(bad("Flat natural exceeds u64"))
    }
    fn integer(&mut self) -> Result<Integer> {
        // Unpack little-endian base-128 groups, dropping zigzag's sign bit.
        let first = self.bits(8)?;
        let mask = if first & 1 == 1 { 255 } else { 0 };
        let mut acc = u16::from((first & 127) >> 1);
        let mut width = 6;
        let mut out = vec![];
        let mut b = first;
        while b >= 128 {
            b = self.bits(8)?;
            acc |= u16::from(b & 127) << width;
            width += 7;
            if width >= 8 {
                out.push(acc as u8 ^ mask);
                acc >>= 8;
                width -= 8
            }
        }
        out.push(acc as u8 ^ mask);
        Ok(Integer::normalize(out))
    }
    fn filler(&mut self) -> Result<()> {
        if self.bits(8 - self.pos % 8)? != 1 {
            return Err(bad("bad Flat filler"));
        }
        Ok(())
    }
    fn bytes(&mut self) -> Result<Vec<u8>> {
        self.filler()?;
        let mut out = vec![];
        loop {
            let n = self.bits(8)?;
            if n == 0 {
                return Ok(out);
            }
            for _ in 0..n {
                out.push(self.bits(8)?)
            }
        }
    }
    fn term(&mut self, d: usize, scope: usize) -> Result<Term> {
        depth(d)?;
        Ok(match self.bits(4)? {
            0 => {
                let i = self.nat()? as usize;
                if i == 0 || i > scope {
                    return Err(bad("invalid De Bruijn index"));
                }
                Term::Var(i)
            }
            1 => Term::Delay(Box::new(self.term(d + 1, scope)?)),
            2 => Term::Lam(Box::new(self.term(d + 1, scope + 1)?)),
            3 => Term::Apply(
                Box::new(self.term(d + 1, scope)?),
                Box::new(self.term(d + 1, scope)?),
            ),
            4 => {
                let mut tags = vec![];
                while self.bits(1)? != 0 {
                    tags.push(self.bits(4)?);
                    depth(tags.len())?
                }
                let mut rest = tags.as_slice();
                let t = ty(&mut rest)?;
                if !rest.is_empty() {
                    return Err(bad("unused type tags"));
                }
                Term::Constant(self.constant(&t, d + 1)?)
            }
            5 => Term::Force(Box::new(self.term(d + 1, scope)?)),
            6 => Term::Error,
            7 => {
                let t = self.bits(7)?;
                let id = if t == 127 { self.nat()? } else { t as u64 };
                if id > 255 || builtin_name(id as u8).is_none() || t == 127 && id < 224 {
                    return Err(unwired(id));
                }
                Term::Builtin(id as u8)
            }
            8 if self.v11 => Term::Constr(self.nat()?, self.terms(d + 1, scope)?),
            9 if self.v11 => Term::Case(
                Box::new(self.term(d + 1, scope)?),
                self.terms(d + 1, scope)?,
            ),
            n => return Err(bad(format!("invalid Flat term tag {n}"))),
        })
    }
    fn terms(&mut self, d: usize, scope: usize) -> Result<Vec<Term>> {
        let mut out = vec![];
        while self.bits(1)? != 0 {
            out.push(self.term(d, scope)?)
        }
        Ok(out)
    }
    fn constant(&mut self, t: &Type, d: usize) -> Result<Constant> {
        depth(d)?;
        Ok(match t {
            Type::Integer => Constant::Integer(self.integer()?),
            Type::Bool => Constant::Bool(self.bits(1)? != 0),
            Type::Unit => Constant::Unit,
            Type::Bytes => Constant::Bytes(self.bytes()?),
            Type::String => Constant::String(
                String::from_utf8(self.bytes()?).map_err(|_| bad("expected UTF-8"))?,
            ),
            Type::Data => Constant::Data(crate::data::decode(&self.bytes()?)?),
            Type::List(t) => {
                let mut a = vec![];
                while self.bits(1)? != 0 {
                    a.push(self.constant(t, d + 1)?)
                }
                Constant::List(*t.clone(), a)
            }
            Type::Pair(a, b) => Constant::Pair(
                Box::new(self.constant(a, d + 1)?),
                Box::new(self.constant(b, d + 1)?),
            ),
        })
    }
}
fn ty(tags: &mut &[u8]) -> Result<Type> {
    let Some((&head, rest)) = tags.split_first() else {
        return Err(bad("missing type tag"));
    };
    *tags = rest;
    Ok(match head {
        0 => Type::Integer,
        1 => Type::Bytes,
        2 => Type::String,
        3 => Type::Unit,
        4 => Type::Bool,
        8 => Type::Data,
        7 if rest.starts_with(&[5]) => {
            *tags = &rest[1..];
            Type::List(Box::new(ty(tags)?))
        }
        7 if rest.starts_with(&[7, 6]) => {
            *tags = &rest[2..];
            Type::Pair(Box::new(ty(tags)?), Box::new(ty(tags)?))
        }
        _ => return Err(bad("invalid Flat type")),
    })
}
