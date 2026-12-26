use crate::{ast::*, bad, depth, Result};

pub fn parse(source: &str) -> Result<Program> {
    let mut p = Parser {
        rest: source,
        scope: vec![],
        v11: false,
    };
    p.expect("(")?;
    p.expect("program")?;
    let version = match p.token()? {
        "1.0.0" => (1, 0, 0),
        "1.1.0" => (1, 1, 0),
        _ => return Err(bad("expected UPLC 1.0.0 or 1.1.0")),
    };
    p.v11 = version.1 == 1;
    let term = p.term(0)?;
    p.expect(")")?;
    p.ws()?;
    if !p.rest.is_empty() {
        return Err(bad("trailing input"));
    }
    Ok(Program { version, term })
}
struct Parser<'a> {
    rest: &'a str,
    scope: Vec<&'a str>,
    v11: bool,
}
impl<'a> Parser<'a> {
    fn ws(&mut self) -> Result<()> {
        loop {
            self.rest = self.rest.trim_start();
            if self.rest.starts_with("--") {
                self.rest = self.rest.split_once('\n').map_or("", |s| s.1)
            } else if let Some(mut s) = self.rest.strip_prefix("{-") {
                let mut n = 1;
                while n > 0 {
                    if s.starts_with("{-") {
                        n += 1;
                        s = &s[2..]
                    } else if s.starts_with("-}") {
                        n -= 1;
                        s = &s[2..]
                    } else {
                        s = &s[s
                            .chars()
                            .next()
                            .ok_or_else(|| bad("open comment"))?
                            .len_utf8()..]
                    }
                }
                self.rest = s
            } else {
                return Ok(());
            }
        }
    }
    fn eat(&mut self, c: char) -> Result<bool> {
        self.ws()?;
        if let Some(s) = self.rest.strip_prefix(c) {
            self.rest = s;
            Ok(true)
        } else {
            Ok(false)
        }
    }
    fn token(&mut self) -> Result<&'a str> {
        self.ws()?;
        let delimiter = |c: char| c.is_whitespace() || "()[],\"".contains(c);
        let n = self.rest.find(delimiter).unwrap_or(self.rest.len());
        if self.rest.is_empty() {
            return Err(bad("unexpected end of text"));
        }
        let (token, s) = self.rest.split_at(n.max(1));
        self.rest = s;
        Ok(token)
    }
    fn expect(&mut self, want: &str) -> Result<()> {
        let t = self.token()?;
        if t != want {
            return Err(bad(format!("expected {want}, found {t}")));
        }
        Ok(())
    }
    fn tag(&mut self) -> Result<u64> {
        self.token()?
            .parse()
            .map_err(|_| bad("invalid constructor tag"))
    }
    fn term(&mut self, d: usize) -> Result<Term> {
        depth(d)?;
        if self.eat('[')? {
            let mut a = self.term(d + 1)?;
            let mut n = 0;
            while !self.eat(']')? {
                n += 1;
                depth(d + n)?;
                a = Term::Apply(Box::new(a), Box::new(self.term(d + n)?))
            }
            return Ok(a);
        }
        if !self.eat('(')? {
            let name = self.token()?;
            return self
                .scope
                .iter()
                .rev()
                .position(|&v| v == name)
                .map(|n| Term::Var(n + 1))
                .ok_or_else(|| bad(format!("free variable {name}")));
        }
        let t = match self.token()? {
            "lam" => {
                let name = self.token()?;
                if name.contains(['(', ')', '[', ']', ',', '"']) {
                    return Err(bad("invalid binder"));
                }
                self.scope.push(name);
                let t = self.term(d + 1)?;
                self.scope.pop();
                Term::Lam(Box::new(t))
            }
            "delay" => Term::Delay(Box::new(self.term(d + 1)?)),
            "force" => Term::Force(Box::new(self.term(d + 1)?)),
            "error" => Term::Error,
            "builtin" => Term::Builtin(builtin_tag(self.token()?)?),
            "con" => {
                let ty = self.ty(0)?;
                Term::Constant(self.constant(&ty, d + 1)?)
            }
            "constr" if self.v11 => return Ok(Term::Constr(self.tag()?, self.terms(d + 1)?)),
            "case" if self.v11 => {
                return Ok(Term::Case(Box::new(self.term(d + 1)?), self.terms(d + 1)?))
            }
            t => return Err(bad(format!("invalid term {t} for this UPLC version"))),
        };
        self.expect(")")?;
        Ok(t)
    }
    fn terms(&mut self, d: usize) -> Result<Vec<Term>> {
        let mut v = vec![];
        while !self.eat(')')? {
            v.push(self.term(d)?)
        }
        Ok(v)
    }
    fn ty(&mut self, d: usize) -> Result<Type> {
        depth(d)?;
        Ok(match self.token()? {
            "integer" => Type::Integer,
            "bytestring" => Type::Bytes,
            "string" => Type::String,
            "bool" => Type::Bool,
            "unit" => Type::Unit,
            "data" => Type::Data,
            "(" => {
                let t = match self.token()? {
                    "pair" => Type::Pair(Box::new(self.ty(d + 1)?), Box::new(self.ty(d + 1)?)),
                    "list" => Type::List(Box::new(self.ty(d + 1)?)),
                    _ => return Err(bad("expected list or pair")),
                };
                self.expect(")")?;
                t
            }
            _ => return Err(bad("unknown constant type")),
        })
    }
    fn bytes(&mut self) -> Result<Vec<u8>> {
        let s = self
            .token()?
            .strip_prefix('#')
            .ok_or_else(|| bad("expected #hex"))?;
        if s.len() % 2 != 0 || !s.is_ascii() {
            return Err(bad("invalid hex"));
        }
        (0..s.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&s[i..i + 2], 16).map_err(|_| bad("invalid hex")))
            .collect()
    }
    fn string(&mut self) -> Result<String> {
        self.expect("\"")?;
        let mut out = String::new();
        loop {
            let mut chars = self.rest.chars();
            let c = match chars.next().ok_or_else(|| bad("unterminated string"))? {
                '"' => {
                    self.rest = chars.as_str();
                    return Ok(out);
                }
                '\\' => match chars.next() {
                    Some(c @ ('"' | '\\' | '\'')) => c,
                    Some('n') => '\n',
                    Some('t') => '\t',
                    Some('r') => '\r',
                    Some('a') => '\x07',
                    Some('b') => '\x08',
                    Some('f') => '\x0c',
                    Some('v') => '\x0b',
                    Some('&') => {
                        self.rest = chars.as_str();
                        continue;
                    }
                    Some(c @ ('0'..='9' | 'x' | 'o')) => {
                        let radix = match c {
                            'x' => 16,
                            'o' => 8,
                            _ => 10,
                        };
                        let s = if radix == 10 {
                            &self.rest[1..]
                        } else {
                            chars.as_str()
                        };
                        let n = s.find(|c: char| !c.is_digit(radix)).unwrap_or(s.len());
                        chars = s[n..].chars();
                        u32::from_str_radix(&s[..n], radix)
                            .ok()
                            .and_then(char::from_u32)
                            .ok_or_else(|| bad("invalid numeric escape"))?
                    }
                    _ => return Err(bad("invalid string escape")),
                },
                c => c,
            };
            out.push(c);
            self.rest = chars.as_str()
        }
    }
    fn list<T>(&mut self, mut read: impl FnMut(&mut Self) -> Result<T>) -> Result<Vec<T>> {
        self.expect("[")?;
        let mut out = vec![];
        if !self.eat(']')? {
            loop {
                out.push(read(self)?);
                if self.eat(']')? {
                    break;
                }
                self.expect(",")?
            }
        }
        Ok(out)
    }
    fn constant(&mut self, ty: &Type, d: usize) -> Result<Constant> {
        depth(d)?;
        Ok(match ty {
            Type::Bool => Constant::Bool(match self.token()? {
                "True" => true,
                "False" => false,
                _ => return Err(bad("invalid bool")),
            }),
            Type::Integer => Constant::Integer(Integer::decimal(self.token()?)?),
            Type::Bytes => Constant::Bytes(self.bytes()?),
            Type::Unit => {
                self.expect("(")?;
                self.expect(")")?;
                Constant::Unit
            }
            Type::String => Constant::String(self.string()?),
            Type::List(t) => Constant::List(*t.clone(), self.list(|p| p.constant(t, d + 1))?),
            Type::Pair(a, b) => {
                self.expect("(")?;
                let x = self.constant(a, d + 1)?;
                self.expect(",")?;
                let y = self.constant(b, d + 1)?;
                self.expect(")")?;
                Constant::Pair(Box::new(x), Box::new(y))
            }
            Type::Data => Constant::Data(self.data(d + 1)?),
        })
    }
    fn data(&mut self, d: usize) -> Result<Data> {
        depth(d)?;
        let wrap = self.eat('(')?;
        let x = match self.token()? {
            "I" => Data::I(Integer::decimal(self.token()?)?),
            "B" => Data::B(self.bytes()?),
            "List" => Data::List(self.list(|p| p.data(d + 1))?),
            "Constr" => Data::Constr(self.tag()?, self.list(|p| p.data(d + 1))?),
            "Map" => Data::Map(self.list(|p| {
                p.expect("(")?;
                let a = p.data(d + 1)?;
                p.expect(",")?;
                let b = p.data(d + 1)?;
                p.expect(")")?;
                Ok((a, b))
            })?),
            _ => return Err(bad("expected Plutus Data")),
        };
        if wrap {
            self.expect(")")?
        }
        Ok(x)
    }
}
