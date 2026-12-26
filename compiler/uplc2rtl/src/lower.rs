//! Symbolic call-by-value evaluation. Pure expressions form a dataflow DAG.
//! The ordered effects carry their path predicates, so a discarded strict
//! argument still traps and an untaken delayed arm never starts a device.
use crate::{
    ast::{unwired, Constant, Term},
    unsupported, Result,
};
use std::{collections::BTreeSet, rc::Rc};

pub type UsedBuiltins = BTreeSet<u8>;
pub type Id = usize;

// Only single-mailbox calls fit the fixed engine. Fp12 (68..=70) needs
// 576 bytes and the PQ verifiers (224..=228) require a stream.
pub fn mailbox_builtin(tag: u8) -> bool {
    matches!(tag, 19 | 21 | 52..=67 | 71 | 86)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Ty {
    Int64,
    BigInt,
    Bool,
    Unit,
    ByteString(usize),
    Constr(u64, Vec<Ty>),
}
impl Ty {
    pub fn bits(&self) -> usize {
        match self {
            Self::Bool | Self::Unit => 1,
            Self::BigInt => 512,
            Self::ByteString(n) => 8 * n.max(&1),
            _ => 64,
        }
    }
    pub fn tag(&self) -> u8 {
        match self {
            Self::Int64 => 1,
            Self::Bool => 2,
            Self::Unit => 3,
            Self::ByteString(_) => 4,
            Self::Constr(..) => 5,
            Self::BigInt => 7,
        }
    }
}
#[derive(Debug)]
pub enum Node {
    Param,
    Reg,
    Literal(Vec<u8>),
    Mux(Id, Id, Id),
    Op(u8, Vec<Id>),
}
#[derive(Debug)]
pub enum Action {
    Fail,
    CheckOverflow(Id),
    Run(Id),
    Recur(Vec<Id>),
}
#[derive(Default, Debug)]
pub struct Circuit {
    pub nodes: Vec<Node>,
    types: Vec<Option<Ty>>,
    pub params: Vec<Id>,
    pub regs: Vec<(Id, Id)>, // state and initial driver
    pub effects: Vec<(Vec<(Id, bool)>, Action)>,
    pub result: Option<Id>,
    pub used: UsedBuiltins,
    pub constr_case: bool,
}
impl Circuit {
    // Propagate bounds along every copy, including cycles through registers
    // and muxes. Only destinations widen. A literal or device keeps its
    // intrinsic width, and each change selects a larger existing bound.
    fn widen_copies(&mut self) {
        let mut copies = self.regs.clone();
        for (_, effect) in &self.effects {
            if let Action::Recur(args) = effect {
                copies.extend(self.regs.iter().zip(args).map(|(&(r, _), &i)| (r, i)));
            }
        }
        for (id, node) in self.nodes.iter().enumerate() {
            if let Node::Mux(_, a, b) = *node {
                copies.extend([(id, a), (id, b)]);
            }
        }
        loop {
            let mut changed = false;
            for &(dst, src) in &copies {
                if let (Ty::ByteString(cap), Ty::ByteString(n)) = (self.ty(dst), self.ty(src)) {
                    if n > cap {
                        self.types[dst] = Some(Ty::ByteString(*n));
                        changed = true;
                    }
                }
            }
            if !changed {
                break;
            }
        }
    }
    pub fn ty(&self, id: Id) -> &Ty {
        self.types[id].as_ref().expect("typed IR")
    }
    fn signal(&mut self, node: Node, ty: Option<Ty>) -> Id {
        let i = self.nodes.len();
        self.nodes.push(node);
        self.types.push(ty);
        i
    }
    fn require(&mut self, id: Id, t: Ty) -> Result<()> {
        let slot = &mut self.types[id];
        match (slot, &t) {
            (slot @ None, _) => *slot = Some(t),
            (Some(Ty::ByteString(old)), Ty::ByteString(n)) => {
                // Multiple reads can impose different bounds. Preserve the
                // fixed sizes of literals and device results.
                if matches!(self.nodes[id], Node::Param | Node::Reg) {
                    *old = (*old).max(*n);
                }
            }
            (Some(old), _) if *old == t => (),
            (Some(old), _) => {
                return Err(unsupported(format!(
                    "expected {t:?}, found {old:?} at signal {id}"
                )))
            }
        }
        Ok(())
    }
}
type Env<'a> = Vec<Value<'a>>;
#[derive(Clone)]
enum Value<'a> {
    Wire(Id),
    Dead,
    Z,
    SelfCall,
    Lambda(&'a Term, Rc<Env<'a>>),
    Delay(&'a Term, Rc<Env<'a>>),
    Choice(Id, Rc<(Self, Self)>),
    Constructor(u64, Vec<Self>),
}
impl Value<'_> {
    fn id(&self) -> Result<Id> {
        match self {
            Self::Wire(i) => Ok(*i),
            _ => Err(unsupported("escaping closure, delay or non-scalar operand")),
        }
    }
}

fn z_comb(t: &Term) -> bool {
    use Term::*;
    let Lam(body) = t else { return false };
    let Apply(left, right) = &**body else {
        return false;
    };
    let Lam(half) = &**right else { return false };
    let Apply(f, v) = &**half else { return false };
    let Lam(v) = &**v else { return false };
    let Apply(xx, arg) = &**v else { return false };
    let self_apply = |t: &Term, i| matches!(t,Apply(x,y) if **x==Var(i)&&**y==Var(i));
    **f == Var(2)
        && **arg == Var(1)
        && self_apply(xx, 2)
        && (left == right || matches!(&**left,Lam(b) if self_apply(b,1)))
}

pub fn lower(mut term: &Term, xip: bool) -> Result<Circuit> {
    let mut b = Builder {
        c: Circuit::default(),
        guard: vec![],
        xip,
        fuel: 8192,
    };
    let mut env = vec![];
    while let Term::Lam(body) = term {
        if env.len() == 16 {
            return Err(unsupported("more than 16 arguments"));
        }
        let id = b.c.signal(Node::Param, None);
        env.push(Value::Wire(id));
        b.c.params.push(id);
        term = body
    }
    let v = b.eval(term, &env, true)?;
    if !matches!(v, Value::Dead) {
        b.c.result = Some(b.scalar(v)?)
    }
    for &(reg, init) in &b.c.regs.clone() {
        let ty = b.c.types[reg]
            .clone()
            .or_else(|| b.c.types[init].clone())
            .ok_or_else(|| unsupported("ambiguous loop register"))?;
        b.c.require(reg, ty.clone())?;
        b.c.require(init, ty)?;
    }
    if b.c.types.iter().any(Option::is_none) {
        return Err(unsupported("cannot infer a unique hardware type"));
    }
    b.c.widen_copies();
    for &id in &b.c.params {
        match b.c.ty(id) {
            Ty::Int64 | Ty::Bool | Ty::Unit | Ty::ByteString(0..=256) => (),
            ty => {
                return Err(unsupported(format!(
                    "unsupported CMD_EXEC parameter {id}: {ty:?}"
                )))
            }
        }
    }
    Ok(b.c)
}

struct Builder {
    c: Circuit,
    guard: Vec<(Id, bool)>,
    xip: bool,
    fuel: usize,
}
impl Builder {
    fn effect(&mut self, a: Action) {
        self.c.effects.push((self.guard.clone(), a))
    }
    fn fail<'a>(&mut self) -> Value<'a> {
        self.effect(Action::Fail);
        Value::Dead
    }
    fn scalar(&mut self, v: Value) -> Result<Id> {
        if let Value::Constructor(tag, fields) = v {
            let mut tys = vec![];
            for f in fields {
                let id = self.scalar(f)?;
                tys.push(
                    self.c.types[id]
                        .clone()
                        .ok_or_else(|| unsupported("unknown field type"))?,
                )
            }
            Ok(self.c.signal(
                Node::Literal(tag.to_le_bytes().to_vec()),
                Some(Ty::Constr(tag, tys)),
            ))
        } else {
            v.id()
        }
    }
    fn literal<'a>(&mut self, k: &Constant) -> Result<Value<'a>> {
        let (t, v) = match k {
            Constant::Integer(x) if x.0.len() <= 64 => {
                let mut v = x.0.clone();
                let t = if v.len() <= 8 { Ty::Int64 } else { Ty::BigInt };
                v.resize(
                    t.bits() / 8,
                    if v.last().unwrap() & 128 == 0 { 0 } else { 255 },
                );
                (t, v)
            }
            Constant::Bytes(x) if x.len() <= 256 => (Ty::ByteString(x.len()), x.clone()),
            Constant::Unit => (Ty::Unit, vec![0]),
            Constant::Bool(v) => (Ty::Bool, vec![*v as u8]),
            _ => return Err(unsupported("constant outside hardware value domain")),
        };
        Ok(Value::Wire(self.c.signal(Node::Literal(v), Some(t))))
    }
    fn eval<'a>(&mut self, t: &'a Term, env: &Env<'a>, tail: bool) -> Result<Value<'a>> {
        self.fuel = self
            .fuel
            .checked_sub(1)
            .ok_or_else(|| unsupported("specialization limit"))?;
        use Term::*;
        match t {
            Var(i) => Ok(env[env.len() - i].clone()),
            Constant(k) => self.literal(k),
            Error => Ok(self.fail()),
            Lam(_) if z_comb(t) => Ok(Value::Z),
            Lam(body) => Ok(Value::Lambda(body, Rc::new(env.clone()))),
            Delay(body) => Ok(Value::Delay(body, Rc::new(env.clone()))),
            Force(inner) => {
                let v = self.eval(inner, env, false)?;
                self.force(v, tail)
            }
            Constr(tag, fields) => {
                self.c.constr_case = true;
                let mut v = vec![];
                for f in fields {
                    let x = self.eval(f, env, false)?;
                    if matches!(x, Value::Dead) {
                        return Ok(x);
                    }
                    v.push(x)
                }
                Ok(Value::Constructor(*tag, v))
            }
            Case(scrut, branches) => {
                self.c.constr_case = true;
                let v = self.eval(scrut, env, false)?;
                if matches!(v, Value::Dead) {
                    return Ok(v);
                }
                let Value::Constructor(tag, args) = v else {
                    return Err(unsupported("dynamic case scrutinee"));
                };
                let Some(branch) = branches.get(tag as usize) else {
                    return Ok(self.fail());
                };
                let mut v = self.eval(branch, env, tail && args.is_empty())?;
                for (i, a) in args.iter().enumerate() {
                    v = self.beta(v, a.clone(), tail && i + 1 == args.len())?
                }
                Ok(v)
            }
            Apply(..) | Builtin(_) => {
                let mut head = t;
                let mut args = vec![];
                while let Apply(f, a) = head {
                    args.push(a.as_ref());
                    head = f
                }
                args.reverse();
                let mut h = head;
                let mut forces = 0;
                while let Force(x) = h {
                    h = x;
                    forces += 1
                }
                if let Builtin(tag) = h {
                    return self.builtin(*tag, forces, &args, env);
                }
                let mut v = self.eval(head, env, false)?;
                for (i, a) in args.iter().enumerate() {
                    if matches!(v, Value::Dead) {
                        return Ok(v);
                    }
                    if matches!(v, Value::Z | Value::SelfCall) {
                        return self.loop_call(v, &args[i..], env, tail);
                    }
                    let x = self.eval(a, env, false)?;
                    if matches!(x, Value::Lambda(..)) {
                        return Err(unsupported("higher-order argument"));
                    }
                    v = self.beta(v, x, tail && i + 1 == args.len())?
                }
                Ok(v)
            }
        }
    }
    fn beta<'a>(&mut self, f: Value<'a>, x: Value<'a>, tail: bool) -> Result<Value<'a>> {
        if matches!(x, Value::Dead) {
            return Ok(x);
        }
        let Value::Lambda(body, capture) = f else {
            return Err(unsupported("dynamic call target"));
        };
        let mut env = (*capture).clone();
        env.push(x);
        self.eval(body, &env, tail)
    }
    fn force<'a>(&mut self, v: Value<'a>, tail: bool) -> Result<Value<'a>> {
        match v {
            Value::Dead => Ok(v),
            Value::Delay(t, env) => self.eval(t, &env, tail),
            Value::Choice(c, pair) => {
                self.guard.push((c, true));
                let a = self.force(pair.0.clone(), tail)?;
                self.guard.pop();
                self.guard.push((c, false));
                let b = self.force(pair.1.clone(), tail)?;
                self.guard.pop();
                self.merge(c, a, b)
            }
            _ => Err(unsupported("force of non-delay or unsaturated builtin")),
        }
    }
    fn merge<'a>(&mut self, c: Id, a: Value<'a>, b: Value<'a>) -> Result<Value<'a>> {
        match (a, b) {
            (Value::Dead, v) | (v, Value::Dead) => Ok(v),
            (Value::Wire(x), Value::Wire(y)) => {
                let ty = self.c.types[x]
                    .clone()
                    .or_else(|| self.c.types[y].clone())
                    .ok_or_else(|| unsupported("ambiguous mux type"))?;
                self.c.require(x, ty.clone())?;
                self.c.require(y, ty.clone())?;
                Ok(Value::Wire(self.c.signal(Node::Mux(c, x, y), Some(ty))))
            }
            (
                x @ (Value::Delay(..) | Value::Choice(..)),
                y @ (Value::Delay(..) | Value::Choice(..)),
            ) => Ok(Value::Choice(c, Rc::new((x, y)))),
            _ => Err(unsupported("incompatible ifThenElse arms")),
        }
    }
    fn loop_call<'a>(
        &mut self,
        callee: Value<'a>,
        args: &[&'a Term],
        env: &Env<'a>,
        tail: bool,
    ) -> Result<Value<'a>> {
        if !tail {
            return Err(unsupported("non-tail recursion or loop in value position"));
        }
        // Z f is evaluated before the first operand. In particular a strict
        // effect in f must precede even an operand that always fails.
        let (function, operands) = if matches!(callee, Value::Z) {
            match self.eval(args[0], env, false)? {
                Value::Dead => return Ok(Value::Dead),
                Value::Lambda(body, capture) => (Some((body, capture)), &args[1..]),
                _ => return Err(unsupported("Z requires a lambda")),
            }
        } else {
            (None, args)
        };
        let mut ids = vec![];
        for arg in operands {
            let v = self.eval(arg, env, false)?;
            if matches!(v, Value::Dead) {
                return Ok(v);
            }
            ids.push(v.id()?)
        }
        let Some((mut body, capture)) = function else {
            if ids.len() != self.c.regs.len() {
                return Err(unsupported("unsaturated recursive call"));
            }
            for (&i, &(r, _)) in ids.iter().zip(self.c.regs.clone().iter()) {
                let t = self.c.types[r]
                    .clone()
                    .or_else(|| self.c.types[i].clone())
                    .ok_or_else(|| unsupported("ambiguous recurrence"))?;
                self.c.require(r, t.clone())?;
                self.c.require(i, t)?;
            }
            self.effect(Action::Recur(ids));
            return Ok(Value::Dead);
        };
        if !self.c.regs.is_empty()
            || !self.guard.is_empty()
            || !self.c.effects.is_empty()
            || ids.is_empty()
        {
            return Err(unsupported("nested loop or effectful initializer"));
        }
        let mut locals = (*capture).clone();
        locals.push(Value::SelfCall);
        for i in ids {
            let Term::Lam(inner) = body else {
                return Err(unsupported("Z arity mismatch"));
            };
            let reg = self.c.signal(Node::Reg, self.c.types[i].clone());
            self.c.regs.push((reg, i));
            locals.push(Value::Wire(reg));
            body = inner
        }
        self.eval(body, &locals, true)
    }
    fn builtin<'a>(
        &mut self,
        tag: u8,
        forces: usize,
        args: &[&'a Term],
        env: &Env<'a>,
    ) -> Result<Value<'a>> {
        use Ty::*;
        let xip = mailbox_builtin(tag);
        if xip && !self.xip {
            return Err(unwired(tag.into()));
        }
        let arity = match tag {
            0..=9 | 15 | 27 | 54 | 56 | 57 | 60 | 61 | 63 | 64 | 67 => 2,
            13 | 18..=20 | 55 | 58 | 59 | 62 | 65 | 66 | 71 | 72 | 86 => 1,
            21 | 26 | 52 | 53 => 3,
            _ => return Err(unwired(tag.into())),
        };
        if args.len() != arity || forces != usize::from(matches!(tag, 26 | 27)) {
            return Err(unsupported(format!(
                "wrong arity or force count for builtin {tag}"
            )));
        }
        self.c.used.insert(tag);
        let mut vs = vec![];
        for a in args {
            let x = self.eval(a, env, false)?;
            if matches!(x, Value::Dead) {
                return Ok(x);
            }
            vs.push(x)
        }
        if tag == 26 {
            let c = vs[0].id()?;
            self.c.require(c, Bool)?;
            let b = vs.pop().unwrap();
            let a = vs.pop().unwrap();
            if let Node::Literal(v) = &self.c.nodes[c] {
                return Ok(if v[0] != 0 { a } else { b });
            }
            return self.merge(c, a, b);
        }
        if tag == 27 {
            self.c.require(vs[0].id()?, Unit)?;
            return Ok(vs.pop().unwrap());
        }
        let ids = vs.iter().map(Value::id).collect::<Result<Vec<_>>>()?;
        let big = tag <= 9 && ids.iter().any(|&i| self.c.types[i] == Some(BigInt));
        for (n, &id) in ids.iter().enumerate() {
            match tag {
                0..=9 if self.c.types[id] == Some(BigInt) => (),
                0..=9 => self.c.require(id, Int64)?,
                56 | 63 if n == 0 => self.c.require(id, Int64)?,
                _ => self
                    .c
                    .require(id, ByteString(if tag == 15 { 32 } else { 128 }))?,
            }
        }
        let t = match tag {
            0..=6 if big => BigInt,
            0..=6 | 13 => Int64,
            18..=20 | 71 => ByteString(32),
            72 => ByteString(28),
            86 => ByteString(20),
            54..=56 | 58..=60 => ByteString(48),
            61..=63 | 65..=67 => ByteString(96),
            _ => Bool,
        };
        let id = self.c.signal(Node::Op(tag, ids), Some(t));
        if big || xip || matches!(tag, 2..=6 | 18 | 20 | 72) {
            self.effect(Action::Run(id))
        } else if tag <= 1 {
            self.effect(Action::CheckOverflow(id))
        }
        Ok(Value::Wire(id))
    }
}
