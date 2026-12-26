use crate::{bad, CompileError, Result};
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Program {
    pub version: (u64, u64, u64),
    pub term: Term,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Term {
    Var(usize),
    Delay(Box<Term>),
    Lam(Box<Term>),
    Apply(Box<Term>, Box<Term>),
    Constant(Constant),
    Force(Box<Term>),
    Error,
    Builtin(u8),
    Constr(u64, Vec<Term>),
    Case(Box<Term>, Vec<Term>),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Type {
    Integer,
    Bytes,
    String,
    Unit,
    Bool,
    List(Box<Type>),
    Pair(Box<Type>, Box<Type>),
    Data,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Constant {
    Integer(Integer),
    Bytes(Vec<u8>),
    String(String),
    Unit,
    Bool(bool),
    List(Type, Vec<Constant>),
    Pair(Box<Constant>, Box<Constant>),
    Data(Data),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Data {
    I(Integer),
    B(Vec<u8>),
    Constr(u64, Vec<Data>),
    List(Vec<Data>),
    Map(Vec<(Data, Data)>),
}

/// Minimal little-endian two's complement. Keep all source bits until lowering.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Integer(pub Vec<u8>);
impl Integer {
    pub(crate) fn from_digits(negative: bool, digits: impl Iterator<Item = u8>, base: u16) -> Self {
        let mut n = vec![0u8];
        for digit in digits {
            let mut carry = u16::from(digit);
            for b in &mut n {
                carry += u16::from(*b) * base;
                *b = carry as u8;
                carry >>= 8
            }
            if carry != 0 {
                n.push(carry as u8)
            }
        }
        if n.last().unwrap() >= &128 {
            n.push(0)
        }
        if negative {
            let mut carry = true;
            for b in &mut n {
                (*b, carry) = (!*b).overflowing_add(carry as u8);
            }
        }
        Self::normalize(n)
    }
    pub(crate) fn normalize(mut n: Vec<u8>) -> Self {
        while n.len() > 1 && n[n.len() - 1] == if n[n.len() - 2] >= 128 { 255 } else { 0 } {
            n.pop();
        }
        Self(n)
    }
    pub fn decimal(s: &str) -> Result<Self> {
        let digits = s.strip_prefix(['-', '+']).unwrap_or(s);
        if digits.is_empty() || digits.len() > 4096 || !digits.bytes().all(|b| b.is_ascii_digit()) {
            return Err(bad("invalid or oversized integer"));
        }
        Ok(Self::from_digits(
            s.starts_with('-'),
            digits.bytes().map(|b| b - b'0'),
            10,
        ))
    }
}

const NAMES: &[&str] = &[
    "addInteger",
    "subtractInteger",
    "multiplyInteger",
    "divideInteger",
    "quotientInteger",
    "remainderInteger",
    "modInteger",
    "equalsInteger",
    "lessThanInteger",
    "lessThanEqualsInteger",
    "appendByteString",
    "consByteString",
    "sliceByteString",
    "lengthOfByteString",
    "indexByteString",
    "equalsByteString",
    "lessThanByteString",
    "lessThanEqualsByteString",
    "sha2_256",
    "sha3_256",
    "blake2b_256",
    "verifyEd25519Signature",
    "appendString",
    "equalsString",
    "encodeUtf8",
    "decodeUtf8",
    "ifThenElse",
    "chooseUnit",
    "trace",
    "fstPair",
    "sndPair",
    "chooseList",
    "mkCons",
    "headList",
    "tailList",
    "nullList",
    "chooseData",
    "constrData",
    "mapData",
    "listData",
    "iData",
    "bData",
    "unConstrData",
    "unMapData",
    "unListData",
    "unIData",
    "unBData",
    "equalsData",
    "mkPairData",
    "mkNilData",
    "mkNilPairData",
    "serialiseData",
    "verifyEcdsaSecp256k1Signature",
    "verifySchnorrSecp256k1Signature",
    "bls12_381_G1_add",
    "bls12_381_G1_neg",
    "bls12_381_G1_scalarMul",
    "bls12_381_G1_equal",
    "bls12_381_G1_compress",
    "bls12_381_G1_uncompress",
    "bls12_381_G1_hashToGroup",
    "bls12_381_G2_add",
    "bls12_381_G2_neg",
    "bls12_381_G2_scalarMul",
    "bls12_381_G2_equal",
    "bls12_381_G2_compress",
    "bls12_381_G2_uncompress",
    "bls12_381_G2_hashToGroup",
    "bls12_381_millerLoop",
    "bls12_381_mulMlResult",
    "bls12_381_finalVerify",
    "keccak_256",
    "blake2b_224",
    "integerToByteString",
    "byteStringToInteger",
    "andByteString",
    "orByteString",
    "xorByteString",
    "complementByteString",
    "readBit",
    "writeBits",
    "replicateByte",
    "shiftByteString",
    "rotateByteString",
    "countSetBits",
    "findFirstSetBit",
    "ripemd_160",
    "expModInteger",
    "dropList",
    "lengthOfArray",
    "listToArray",
    "indexArray",
    "bls12_381_G1_multiScalarMul",
    "bls12_381_G2_multiScalarMul",
    "insertCoin",
    "lookupCoin",
    "unionValue",
    "valueContains",
    "valueData",
    "unValueData",
    "scaleValue",
];
const PQ: &[&str] = &[
    "verifySlhDsaSha2_128s",
    "verifyFnDsa512",
    "verifyMlDsa44",
    "verifyMlDsa65",
    "verifyMlDsa87",
];
pub fn builtin_name(tag: u8) -> Option<&'static str> {
    if tag >= 224 {
        PQ.get((tag - 224) as usize)
    } else {
        NAMES.get(tag as usize)
    }
    .copied()
}
pub(crate) fn builtin_tag(name: &str) -> Result<u8> {
    (0..=255)
        .find(|&i| builtin_name(i) == Some(name))
        .ok_or_else(|| CompileError::UnsupportedBuiltin {
            name: name.into(),
            tag: None,
        })
}
pub(crate) fn unwired(tag: u64) -> CompileError {
    CompileError::UnsupportedBuiltin {
        name: u8::try_from(tag)
            .ok()
            .and_then(builtin_name)
            .unwrap_or("unknown")
            .into(),
        tag: Some(tag),
    }
}
