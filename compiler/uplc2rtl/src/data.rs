//! Plutus Data is a CBOR item inside a Flat bytestring.
use crate::{
    ast::{Data, Integer},
    bad, depth, Result,
};
pub fn decode(bytes: &[u8]) -> Result<Data> {
    let mut c = Cbor(bytes);
    let value = c.item(0)?;
    if !c.0.is_empty() {
        return Err(bad("trailing CBOR"));
    }
    Ok(value)
}
struct Cbor<'a>(&'a [u8]);
impl<'a> Cbor<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8]> {
        let (a, b) = self
            .0
            .split_at_checked(n)
            .ok_or_else(|| bad("truncated CBOR"))?;
        self.0 = b;
        Ok(a)
    }
    fn chunk(&mut self, size: u64) -> Result<&'a [u8]> {
        if size > 64 {
            return Err(bad("Plutus CBOR byte string chunk exceeds 64 bytes"));
        }
        self.take(size as usize)
    }
    fn head(&mut self) -> Result<(u8, Option<u64>)> {
        let h = self.take(1)?[0];
        Ok((
            h >> 5,
            match h & 31 {
                n @ 0..=23 => Some(n.into()),
                n @ 24..=27 => Some(
                    self.take(1 << (n - 24))?
                        .iter()
                        .fold(0, |v, &b| v << 8 | u64::from(b)),
                ),
                31 => None,
                _ => return Err(bad("invalid CBOR length")),
            },
        ))
    }
    fn more(&mut self, n: Option<u64>, i: usize) -> bool {
        if let Some(n) = n {
            return (i as u64) < n;
        }
        if self.0.first() == Some(&255) {
            self.0 = &self.0[1..];
            false
        } else {
            true
        }
    }
    fn item(&mut self, d: usize) -> Result<Data> {
        depth(d)?;
        let (kind, n) = self.head()?;
        let invalid = || bad("invalid Plutus Data CBOR");
        Ok(match kind {
            0 | 1 => {
                let mut x = n.ok_or_else(invalid)?.to_le_bytes().to_vec();
                x.push(0);
                if kind == 1 {
                    x.iter_mut().for_each(|b| *b = !*b)
                }
                Data::I(Integer::normalize(x))
            }
            2 => {
                if let Some(size) = n {
                    Data::B(self.chunk(size)?.to_vec())
                } else {
                    let mut buf = vec![];
                    while self.more(None, 0) {
                        let (2, Some(len)) = self.head()? else {
                            return Err(invalid());
                        };
                        buf.extend(self.chunk(len)?)
                    }
                    Data::B(buf)
                }
            }
            4 => {
                let mut v = vec![];
                while self.more(n, v.len()) {
                    v.push(self.item(d + 1)?)
                }
                Data::List(v)
            }
            5 => {
                let mut v = vec![];
                while self.more(n, v.len()) {
                    v.push((self.item(d + 1)?, self.item(d + 1)?))
                }
                Data::Map(v)
            }
            6 => match n.ok_or_else(invalid)? {
                t @ (2 | 3) => {
                    let Data::B(mut x) = self.item(d + 1)? else {
                        return Err(invalid());
                    };
                    x.reverse();
                    x.push(0);
                    if t == 3 {
                        x.iter_mut().for_each(|b| *b = !*b)
                    }
                    Data::I(Integer::normalize(x))
                }
                102 => {
                    let (4, len) = self.head()? else {
                        return Err(invalid());
                    };
                    let (0, Some(tag)) = self.head()? else {
                        return Err(invalid());
                    };
                    let Data::List(fields) = self.item(d + 1)? else {
                        return Err(invalid());
                    };
                    if len.is_some_and(|l| l != 2) || self.more(len, 2) {
                        return Err(invalid());
                    }
                    Data::Constr(tag, fields)
                }
                t @ (121..=127 | 1280..=1400) => {
                    let Data::List(fields) = self.item(d + 1)? else {
                        return Err(invalid());
                    };
                    Data::Constr(if t < 128 { t - 121 } else { t - 1280 + 7 }, fields)
                }
                _ => return Err(invalid()),
            },
            _ => return Err(invalid()),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plutus_chunk_limit() {
        for prefix in [vec![], vec![0xc2], vec![0xc3]] {
            let check = |chunks: &[usize], indefinite: bool| {
                let mut bytes = prefix.clone();
                if indefinite {
                    bytes.push(0x5f);
                }
                for &n in chunks {
                    bytes.extend([0x58, n as u8]);
                    bytes.extend(vec![42; n]);
                }
                if indefinite {
                    bytes.push(0xff);
                }
                decode(&bytes)
            };
            assert!(check(&[64], false).is_ok());
            assert!(check(&[65], false).is_err());
            assert!(check(&[65], true).is_err());
            assert!(check(&[64, 1], true).is_ok());
        }
    }
}
