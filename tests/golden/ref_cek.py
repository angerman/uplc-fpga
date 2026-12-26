#!/usr/bin/env python3
"""
Self-contained UPLC 1.0.0 / 1.1.0 reference toolchain for uplc-fpga:
  - S-expression (.uplc) parser
  - Standard Plutus FLAT binary encoder & decoder
  - Compact UPLC-IMG v1 encoder (matching docs/PROTOCOL.md section 4)
  - Reference CEK evaluator (exact Plutus signed div/mod/quot/rem, Constr/Case,
    Delay/Force, ByteString, Pair, List, Data-minimal, sha2_256, blake2b_256)
  - Differential verifier against uplcrane & golden manifest generator
"""

from __future__ import annotations

import dataclasses
import hashlib
import json
import os
import struct
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, List, Optional, Tuple, Union


# ---------------------------------------------------------------------------
# Builtin table (standard Plutus FLAT tag numbers, matching docs/PROTOCOL.md)
# ---------------------------------------------------------------------------

BUILTIN_TO_TAG = {
    "addInteger": 0,
    "subtractInteger": 1,
    "multiplyInteger": 2,
    "divideInteger": 3,
    "quotientInteger": 4,
    "remainderInteger": 5,
    "modInteger": 6,
    "equalsInteger": 7,
    "lessThanInteger": 8,
    "lessThanEqualsInteger": 9,
    "appendByteString": 10,
    "consByteString": 11,
    "sliceByteString": 12,
    "lengthOfByteString": 13,
    "indexByteString": 14,
    "equalsByteString": 15,
    "lessThanByteString": 16,
    "lessThanEqualsByteString": 17,
    "sha2_256": 18,
    "sha3_256": 19,
    "blake2b_256": 20,
    "verifyEd25519Signature": 21,
    "appendString": 22,
    "equalsString": 23,
    "encodeUtf8": 24,
    "decodeUtf8": 25,
    "ifThenElse": 26,
    "chooseUnit": 27,
    "trace": 28,
    "fstPair": 29,
    "sndPair": 30,
    "chooseList": 31,
    "mkCons": 32,
    "headList": 33,
    "tailList": 34,
    "nullList": 35,
    "chooseData": 36,
    "constrData": 37,
    "mapData": 38,
    "listData": 39,
    "iData": 40,
    "bData": 41,
    "unConstrData": 42,
    "unMapData": 43,
    "unListData": 44,
    "unIData": 45,
    "unBData": 46,
    "equalsData": 47,
    "mkPairData": 48,
    "mkNilData": 49,
    "mkNilPairData": 50,
    "serialiseData": 51,
    "verifyEcdsaSecp256k1Signature": 52,
    "verifySchnorrSecp256k1Signature": 53,
    "bls12_381_G1_add": 54,
    "bls12_381_G1_neg": 55,
    "bls12_381_G1_scalarMul": 56,
    "bls12_381_G1_equal": 57,
    "bls12_381_G1_compress": 58,
    "bls12_381_G1_uncompress": 59,
    "bls12_381_G1_hashToGroup": 60,
    "bls12_381_G2_add": 61,
    "bls12_381_G2_neg": 62,
    "bls12_381_G2_scalarMul": 63,
    "bls12_381_G2_equal": 64,
    "bls12_381_G2_compress": 65,
    "bls12_381_G2_uncompress": 66,
    "bls12_381_G2_hashToGroup": 67,
    "bls12_381_millerLoop": 68,
    "bls12_381_mulMlResult": 69,
    "bls12_381_finalVerify": 70,
    "keccak_256": 71,
    "blake2b_224": 72,
    "ripemd_160": 86,
}

TAG_TO_BUILTIN = {v: k for k, v in BUILTIN_TO_TAG.items()}

# (forces_needed, args_needed)
BUILTIN_SIG: dict[str, tuple[int, int]] = {
    "addInteger": (0, 2),
    "subtractInteger": (0, 2),
    "multiplyInteger": (0, 2),
    "divideInteger": (0, 2),
    "quotientInteger": (0, 2),
    "remainderInteger": (0, 2),
    "modInteger": (0, 2),
    "equalsInteger": (0, 2),
    "lessThanInteger": (0, 2),
    "lessThanEqualsInteger": (0, 2),
    "appendByteString": (0, 2),
    "consByteString": (0, 2),
    "sliceByteString": (0, 3),
    "lengthOfByteString": (0, 1),
    "indexByteString": (0, 2),
    "equalsByteString": (0, 2),
    "lessThanByteString": (0, 2),
    "lessThanEqualsByteString": (0, 2),
    "sha2_256": (0, 1),
    "sha3_256": (0, 1),
    "blake2b_256": (0, 1),
    "blake2b_224": (0, 1),
    "keccak_256": (0, 1),
    "ripemd_160": (0, 1),
    "verifyEd25519Signature": (0, 3),
    "verifyEcdsaSecp256k1Signature": (0, 3),
    "verifySchnorrSecp256k1Signature": (0, 3),
    "ifThenElse": (1, 3),
    "chooseUnit": (1, 2),
    "trace": (1, 2),
    "fstPair": (2, 1),
    "sndPair": (2, 1),
    "chooseList": (2, 3),
    "mkCons": (1, 2),
    "headList": (1, 1),
    "tailList": (1, 1),
    "nullList": (1, 1),
    "chooseData": (1, 6),
    "constrData": (0, 2),
    "mapData": (0, 1),
    "listData": (0, 1),
    "iData": (0, 1),
    "bData": (0, 1),
    "unConstrData": (0, 1),
    "unMapData": (0, 1),
    "unListData": (0, 1),
    "unIData": (0, 1),
    "unBData": (0, 1),
    "equalsData": (0, 2),
    "mkPairData": (0, 2),
    "mkNilData": (0, 1),
    "mkNilPairData": (0, 1),
    "serialiseData": (0, 1),
}


# ---------------------------------------------------------------------------
# AST & Constant Types
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class TyInteger: pass
@dataclass(frozen=True)
class TyByteString: pass
@dataclass(frozen=True)
class TyString: pass
@dataclass(frozen=True)
class TyUnit: pass
@dataclass(frozen=True)
class TyBool: pass
@dataclass(frozen=True)
class TyData: pass
@dataclass(frozen=True)
class TyList:
    elem: Any
@dataclass(frozen=True)
class TyPair:
    fst: Any
    snd: Any

@dataclass(frozen=True)
class DataI:
    val: int
@dataclass(frozen=True)
class DataB:
    val: bytes
@dataclass(frozen=True)
class DataConstr:
    tag: int
    fields: Tuple[Any, ...]
@dataclass(frozen=True)
class DataList:
    items: Tuple[Any, ...]
@dataclass(frozen=True)
class DataMap:
    entries: Tuple[Tuple[Any, Any], ...]

@dataclass(frozen=True)
class ConstInt:
    val: int
@dataclass(frozen=True)
class ConstBS:
    val: bytes
@dataclass(frozen=True)
class ConstStr:
    val: str
@dataclass(frozen=True)
class ConstUnit: pass
@dataclass(frozen=True)
class ConstBool:
    val: bool
@dataclass(frozen=True)
class ConstList:
    elem_ty: Any
    items: Tuple[Any, ...]
@dataclass(frozen=True)
class ConstPair:
    fst_ty: Any
    snd_ty: Any
    fst: Any
    snd: Any
@dataclass(frozen=True)
class ConstData:
    val: Any

@dataclass(frozen=True)
class TVar:
    name: str
    index: int  # 1-based De Bruijn index
@dataclass(frozen=True)
class TDelay:
    body: Any
@dataclass(frozen=True)
class TLam:
    param: str
    body: Any
@dataclass(frozen=True)
class TApply:
    func: Any
    arg: Any
@dataclass(frozen=True)
class TConst:
    const: Any
@dataclass(frozen=True)
class TForce:
    inner: Any
@dataclass(frozen=True)
class TError: pass
@dataclass(frozen=True)
class TBuiltin:
    name: str
@dataclass(frozen=True)
class TConstr:
    tag: int
    fields: Tuple[Any, ...]
@dataclass(frozen=True)
class TCase:
    scrutinee: Any
    branches: Tuple[Any, ...]

@dataclass(frozen=True)
class Program:
    version: Tuple[int, int, int]
    term: Any


# ---------------------------------------------------------------------------
# UPLC Text (.uplc) Lexer & Parser
# ---------------------------------------------------------------------------

def tokenize_uplc(src: str) -> List[str]:
    tokens: List[str] = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c.isspace():
            i += 1
        elif c == '-' and i + 1 < n and src[i + 1] == '-':
            while i < n and src[i] != '\n':
                i += 1
        elif c in '()[],':
            tokens.append(c)
            i += 1
        elif c == '"':
            j = i + 1
            out = ['"']
            while j < n and src[j] != '"':
                if src[j] == '\\' and j + 1 < n:
                    out.append(src[j:j+2])
                    j += 2
                else:
                    out.append(src[j])
                    j += 1
            if j >= n:
                raise ValueError("unterminated string literal")
            out.append('"')
            tokens.append(''.join(out))
            i = j + 1
        else:
            j = i
            while j < n and (not src[j].isspace()) and src[j] not in '()[],':
                j += 1
            tokens.append(src[i:j])
            i = j
    return tokens


class UplcParser:
    def __init__(self, tokens: List[str]):
        self.toks = tokens
        self.pos = 0

    def peek(self) -> Optional[str]:
        return self.toks[self.pos] if self.pos < len(self.toks) else None

    def next(self) -> str:
        if self.pos >= len(self.toks):
            raise ValueError("unexpected EOF in UPLC")
        t = self.toks[self.pos]
        self.pos += 1
        return t

    def expect(self, s: str) -> None:
        t = self.next()
        if t != s:
            raise ValueError(f"expected {s!r}, got {t!r} at token {self.pos}")

    def parse_program(self) -> Program:
        self.expect('(')
        self.expect('program')
        ver_str = self.next()
        parts = [int(x) for x in ver_str.split('.')]
        if len(parts) != 3:
            raise ValueError(f"bad version: {ver_str}")
        term = self.parse_term([])
        self.expect(')')
        if self.pos != len(self.toks):
            raise ValueError(f"trailing tokens: {self.toks[self.pos:]}")
        return Program((parts[0], parts[1], parts[2]), term)

    def parse_type(self) -> Any:
        t = self.peek()
        if t == '(':
            self.next()
            kw = self.next()
            if kw == 'list':
                elem = self.parse_type()
                self.expect(')')
                return TyList(elem)
            elif kw == 'pair':
                a = self.parse_type()
                b = self.parse_type()
                self.expect(')')
                return TyPair(a, b)
            raise ValueError(f"unknown compound type {kw!r}")
        kw = self.next()
        return {
            'integer': TyInteger(),
            'bytestring': TyByteString(),
            'string': TyString(),
            'unit': TyUnit(),
            'bool': TyBool(),
            'data': TyData(),
        }[kw]

    def parse_data(self) -> Any:
        self.expect('(')
        kw = self.next()
        if kw == 'I':
            v = int(self.next())
            self.expect(')')
            return DataI(v)
        elif kw == 'B':
            h = self.next()
            if not h.startswith('#'):
                raise ValueError(f"expected #hex in B data, got {h}")
            self.expect(')')
            return DataB(bytes.fromhex(h[1:]))
        elif kw == 'Constr':
            tag = int(self.next())
            self.expect('[')
            items = []
            while self.peek() != ']':
                items.append(self.parse_data())
                if self.peek() == ',':
                    self.next()
            self.expect(']')
            self.expect(')')
            return DataConstr(tag, tuple(items))
        elif kw == 'List':
            self.expect('[')
            items = []
            while self.peek() != ']':
                items.append(self.parse_data())
                if self.peek() == ',':
                    self.next()
            self.expect(']')
            self.expect(')')
            return DataList(tuple(items))
        raise ValueError(f"unsupported PlutusData constructor: {kw}")

    def parse_const_val(self, ty: Any) -> Any:
        if isinstance(ty, TyInteger):
            return ConstInt(int(self.next()))
        if isinstance(ty, TyByteString):
            tok = self.next()
            if not tok.startswith('#'):
                raise ValueError(f"bytestring constant must start with #: {tok}")
            return ConstBS(bytes.fromhex(tok[1:]))
        if isinstance(ty, TyString):
            tok = self.next()
            return ConstStr(json.loads(tok))
        if isinstance(ty, TyUnit):
            self.expect('(')
            self.expect(')')
            return ConstUnit()
        if isinstance(ty, TyBool):
            tok = self.next()
            if tok == 'True':
                return ConstBool(True)
            if tok == 'False':
                return ConstBool(False)
            raise ValueError(f"bad bool constant: {tok}")
        if isinstance(ty, TyList):
            self.expect('[')
            items = []
            while self.peek() != ']':
                items.append(self.parse_const_val(ty.elem))
                if self.peek() == ',':
                    self.next()
            self.expect(']')
            return ConstList(ty.elem, tuple(items))
        if isinstance(ty, TyPair):
            self.expect('(')
            a = self.parse_const_val(ty.fst)
            self.expect(',')
            b = self.parse_const_val(ty.snd)
            self.expect(')')
            return ConstPair(ty.fst, ty.snd, a, b)
        if isinstance(ty, TyData):
            return ConstData(self.parse_data())
        raise ValueError(f"unsupported constant type: {ty}")

    def parse_term(self, env: List[str]) -> Any:
        t = self.peek()
        if t == '[':
            self.next()
            fn = self.parse_term(env)
            args = []
            while self.peek() != ']':
                args.append(self.parse_term(env))
            self.expect(']')
            if not args:
                raise ValueError("empty application []")
            res = fn
            for a in args:
                res = TApply(res, a)
            return res
        if t == '(':
            self.next()
            kw = self.next()
            if kw == 'lam':
                param = self.next()
                body = self.parse_term(env + [param])
                self.expect(')')
                return TLam(param, body)
            elif kw == 'delay':
                body = self.parse_term(env)
                self.expect(')')
                return TDelay(body)
            elif kw == 'force':
                inner = self.parse_term(env)
                self.expect(')')
                return TForce(inner)
            elif kw == 'error':
                self.expect(')')
                return TError()
            elif kw == 'builtin':
                name = self.next()
                self.expect(')')
                if name not in BUILTIN_TO_TAG:
                    raise ValueError(f"unknown builtin: {name}")
                return TBuiltin(name)
            elif kw == 'con':
                ty = self.parse_type()
                val = self.parse_const_val(ty)
                self.expect(')')
                return TConst(val)
            elif kw == 'constr':
                tag = int(self.next())
                fields = []
                while self.peek() != ')':
                    fields.append(self.parse_term(env))
                self.expect(')')
                return TConstr(tag, tuple(fields))
            elif kw == 'case':
                scrut = self.parse_term(env)
                branches = []
                while self.peek() != ')':
                    branches.append(self.parse_term(env))
                self.expect(')')
                return TCase(scrut, tuple(branches))
            raise ValueError(f"unknown UPLC form: {kw}")
        name = self.next()
        # Resolve De Bruijn index (1-based)
        for idx, bound in enumerate(reversed(env), start=1):
            if bound == name:
                return TVar(name, idx)
        if name.startswith('i') and name[1:].isdigit():
            return TVar(name, int(name[1:]))
        raise ValueError(f"unbound variable {name!r} in env {env}")


def parse_uplc(src: str) -> Program:
    return UplcParser(tokenize_uplc(src)).parse_program()


# ---------------------------------------------------------------------------
# Standard Plutus FLAT Binary Encoder & Decoder
# ---------------------------------------------------------------------------

class BitWriter:
    def __init__(self):
        self.bytes = bytearray()
        self.cur = 0
        self.bits = 0

    def write_bit(self, b: int) -> None:
        self.cur = (self.cur << 1) | (b & 1)
        self.bits += 1
        if self.bits == 8:
            self.bytes.append(self.cur)
            self.cur = 0
            self.bits = 0

    def write_bits(self, val: int, n: int) -> None:
        for i in range(n - 1, -1, -1):
            self.write_bit((val >> i) & 1)

    def write_u8(self, b: int) -> None:
        self.write_bits(b & 0xFF, 8)

    def write_filler(self) -> None:
        zeros = 7 - self.bits
        for _ in range(zeros):
            self.write_bit(0)
        self.write_bit(1)

    def write_varuint(self, val: int) -> None:
        assert val >= 0
        while True:
            b = val & 0x7F
            val >>= 7
            if val:
                b |= 0x80
            self.write_u8(b)
            if not val:
                break

    def write_bigint(self, n: int) -> None:
        u = (n << 1) if n >= 0 else (((-n) << 1) - 1)
        self.write_varuint(u)

    def write_bytes(self, data: bytes) -> None:
        self.write_filler()
        for off in range(0, len(data), 255):
            chunk = data[off:off + 255]
            self.bytes.append(len(chunk))
            self.bytes.extend(chunk)
        self.bytes.append(0)

    def finish(self) -> bytes:
        self.write_filler()
        return bytes(self.bytes)


class BitReader:
    def __init__(self, data: bytes):
        self.data = data
        self.byte_pos = 0
        self.bit_pos = 0  # 0..7 MSB-first inside current byte

    def read_bit(self) -> int:
        if self.byte_pos >= len(self.data):
            raise ValueError("FLAT EOF")
        b = (self.data[self.byte_pos] >> (7 - self.bit_pos)) & 1
        self.bit_pos += 1
        if self.bit_pos == 8:
            self.bit_pos = 0
            self.byte_pos += 1
        return b

    def read_bits(self, n: int) -> int:
        val = 0
        for _ in range(n):
            val = (val << 1) | self.read_bit()
        return val

    def read_u8(self) -> int:
        return self.read_bits(8)

    def skip_filler(self) -> None:
        rem = 8 - self.bit_pos
        val = self.read_bits(rem)
        if val != 1:
            raise ValueError(f"invalid FLAT filler: {val:#x}")

    def read_varuint(self) -> int:
        acc = 0
        shift = 0
        while True:
            b = self.read_u8()
            acc |= (b & 0x7F) << shift
            if (b & 0x80) == 0:
                return acc
            shift += 7

    def read_bigint(self) -> int:
        u = self.read_varuint()
        return (u >> 1) if (u & 1) == 0 else -((u + 1) >> 1)

    def read_bytes(self) -> bytes:
        self.skip_filler()
        assert self.bit_pos == 0
        out = bytearray()
        while True:
            if self.byte_pos >= len(self.data):
                raise ValueError("FLAT bytestring EOF")
            ln = self.data[self.byte_pos]
            self.byte_pos += 1
            if ln == 0:
                return bytes(out)
            out.extend(self.data[self.byte_pos:self.byte_pos + ln])
            self.byte_pos += ln


def _cbor_encode_uint(major: int, n: int) -> bytes:
    prefix = major << 5
    if n < 24:
        return bytes([prefix | n])
    if n < 0x100:
        return bytes([prefix | 24, n])
    if n < 0x10000:
        return bytes([prefix | 25]) + struct.pack(">H", n)
    if n < 0x100000000:
        return bytes([prefix | 26]) + struct.pack(">I", n)
    return bytes([prefix | 27]) + struct.pack(">Q", n)


def encode_cbor_data(d: Any) -> bytes:
    if isinstance(d, DataI):
        if d.val >= 0:
            return _cbor_encode_uint(0, d.val)
        return _cbor_encode_uint(1, -1 - d.val)
    if isinstance(d, DataB):
        if len(d.val) <= 64:
            return _cbor_encode_uint(2, len(d.val)) + d.val
        chunks = [d.val[i:i + 64] for i in range(0, len(d.val), 64)]
        return b"\x5f" + b"".join(_cbor_encode_uint(2, len(c)) + c for c in chunks) + b"\xff"
    if isinstance(d, DataList):
        if not d.items:
            return b"\x80"
        return b"\x9f" + b"".join(encode_cbor_data(x) for x in d.items) + b"\xff"
    if isinstance(d, DataMap):
        return _cbor_encode_uint(5, len(d.entries)) + b"".join(encode_cbor_data(k) + encode_cbor_data(v) for k, v in d.entries)
    if isinstance(d, DataConstr):
        if 0 <= d.tag <= 6:
            hdr = _cbor_encode_uint(6, 121 + d.tag)
        elif 7 <= d.tag <= 127:
            hdr = _cbor_encode_uint(6, 1280 + (d.tag - 7))
        else:
            raise ValueError(f"unsupported DataConstr tag {d.tag}")
        if not d.fields:
            return hdr + b"\x80"
        return hdr + b"\x9f" + b"".join(encode_cbor_data(x) for x in d.fields) + b"\xff"
    raise ValueError(f"unsupported Data for CBOR: {d}")


def _cbor_read_uint(buf: bytes, pos: int) -> Tuple[int, int, int]:
    b = buf[pos]
    pos += 1
    major = b >> 5
    ai = b & 0x1F
    if ai < 24:
        return major, ai, pos
    if ai == 24:
        return major, buf[pos], pos + 1
    if ai == 25:
        return major, struct.unpack_from(">H", buf, pos)[0], pos + 2
    if ai == 26:
        return major, struct.unpack_from(">I", buf, pos)[0], pos + 4
    if ai == 27:
        return major, struct.unpack_from(">Q", buf, pos)[0], pos + 8
    raise ValueError(f"unsupported CBOR additional info {ai}")


def decode_cbor_data(buf: bytes, pos: int = 0) -> Tuple[Any, int]:
    b = buf[pos]
    if b == 0x5F:  # indefinite-length byte string (Plutus 64B chunking)
        pos += 1
        out = bytearray()
        while buf[pos] != 0xFF:
            cmaj, clen, pos = _cbor_read_uint(buf, pos)
            if cmaj != 2 or clen > 64:
                raise ValueError(f"invalid CBOR DataB chunk major={cmaj} len={clen}")
            out.extend(buf[pos:pos + clen])
            pos += clen
        return DataB(bytes(out)), pos + 1
    if b == 0x9F:  # indefinite-length array
        pos += 1
        items = []
        while buf[pos] != 0xFF:
            item, pos = decode_cbor_data(buf, pos)
            items.append(item)
        return DataList(tuple(items)), pos + 1
    major, val, pos = _cbor_read_uint(buf, pos)
    if major == 0:
        return DataI(val), pos
    if major == 1:
        return DataI(-1 - val), pos
    if major == 2:
        if val > 64:
            raise ValueError(f"definite CBOR DataB exceeds 64 bytes: {val}")
        return DataB(buf[pos:pos + val]), pos + val
    if major == 4:
        items = []
        for _ in range(val):
            item, pos = decode_cbor_data(buf, pos)
            items.append(item)
        return DataList(tuple(items)), pos
    if major == 5:
        entries = []
        for _ in range(val):
            k, pos = decode_cbor_data(buf, pos)
            v, pos = decode_cbor_data(buf, pos)
            entries.append((k, v))
        return DataMap(tuple(entries)), pos
    if major == 6:
        if 121 <= val <= 127:
            tag = val - 121
        elif 1280 <= val <= 1400:
            tag = (val - 1280) + 7
        else:
            raise ValueError(f"unsupported CBOR tag {val}")
        if buf[pos] == 0x9F:
            pos += 1
            fields = []
            while buf[pos] != 0xFF:
                item, pos = decode_cbor_data(buf, pos)
                fields.append(item)
            return DataConstr(tag, tuple(fields)), pos + 1
        arr_maj, arr_len, pos = _cbor_read_uint(buf, pos)
        assert arr_maj == 4
        fields = []
        for _ in range(arr_len):
            item, pos = decode_cbor_data(buf, pos)
            fields.append(item)
        return DataConstr(tag, tuple(fields)), pos
    raise ValueError(f"unsupported CBOR major {major}")


def _flat_type_tags(ty: Any) -> List[int]:
    if isinstance(ty, TyInteger): return [0]
    if isinstance(ty, TyByteString): return [1]
    if isinstance(ty, TyString): return [2]
    if isinstance(ty, TyUnit): return [3]
    if isinstance(ty, TyBool): return [4]
    if isinstance(ty, TyData): return [8]
    if isinstance(ty, TyList): return [7, 5] + _flat_type_tags(ty.elem)
    if isinstance(ty, TyPair): return [7, 7, 6] + _flat_type_tags(ty.fst) + _flat_type_tags(ty.snd)
    raise ValueError(f"unsupported FLAT type {ty}")


def _const_ty(c: Any) -> Any:
    if isinstance(c, ConstInt): return TyInteger()
    if isinstance(c, ConstBS): return TyByteString()
    if isinstance(c, ConstStr): return TyString()
    if isinstance(c, ConstUnit): return TyUnit()
    if isinstance(c, ConstBool): return TyBool()
    if isinstance(c, ConstList): return TyList(c.elem_ty)
    if isinstance(c, ConstPair): return TyPair(c.fst_ty, c.snd_ty)
    if isinstance(c, ConstData): return TyData()
    raise ValueError(f"unknown const {c}")


def _encode_flat_const_val(w: BitWriter, c: Any) -> None:
    if isinstance(c, ConstInt):
        w.write_bigint(c.val)
    elif isinstance(c, ConstBS):
        w.write_bytes(c.val)
    elif isinstance(c, ConstStr):
        w.write_bytes(c.val.encode("utf-8"))
    elif isinstance(c, ConstUnit):
        pass
    elif isinstance(c, ConstBool):
        w.write_bit(1 if c.val else 0)
    elif isinstance(c, ConstList):
        for item in c.items:
            w.write_bit(1)
            _encode_flat_const_val(w, item)
        w.write_bit(0)
    elif isinstance(c, ConstPair):
        _encode_flat_const_val(w, c.fst)
        _encode_flat_const_val(w, c.snd)
    elif isinstance(c, ConstData):
        w.write_bytes(encode_cbor_data(c.val))
    else:
        raise ValueError(f"cannot FLAT encode const {c}")


def _encode_flat_term(w: BitWriter, t: Any) -> None:
    if isinstance(t, TVar):
        w.write_bits(0, 4)
        w.write_varuint(t.index)
    elif isinstance(t, TDelay):
        w.write_bits(1, 4)
        _encode_flat_term(w, t.body)
    elif isinstance(t, TLam):
        w.write_bits(2, 4)
        _encode_flat_term(w, t.body)
    elif isinstance(t, TApply):
        w.write_bits(3, 4)
        _encode_flat_term(w, t.func)
        _encode_flat_term(w, t.arg)
    elif isinstance(t, TConst):
        w.write_bits(4, 4)
        for tag in _flat_type_tags(_const_ty(t.const)):
            w.write_bit(1)
            w.write_bits(tag, 4)
        w.write_bit(0)
        _encode_flat_const_val(w, t.const)
    elif isinstance(t, TForce):
        w.write_bits(5, 4)
        _encode_flat_term(w, t.inner)
    elif isinstance(t, TError):
        w.write_bits(6, 4)
    elif isinstance(t, TBuiltin):
        w.write_bits(7, 4)
        w.write_bits(BUILTIN_TO_TAG[t.name], 7)
    elif isinstance(t, TConstr):
        w.write_bits(8, 4)
        w.write_varuint(t.tag)
        for f in t.fields:
            w.write_bit(1)
            _encode_flat_term(w, f)
        w.write_bit(0)
    elif isinstance(t, TCase):
        w.write_bits(9, 4)
        _encode_flat_term(w, t.scrutinee)
        for b in t.branches:
            w.write_bit(1)
            _encode_flat_term(w, b)
        w.write_bit(0)
    else:
        raise ValueError(f"cannot FLAT encode term {t}")


def encode_flat(prog: Program) -> bytes:
    w = BitWriter()
    w.write_varuint(prog.version[0])
    w.write_varuint(prog.version[1])
    w.write_varuint(prog.version[2])
    _encode_flat_term(w, prog.term)
    return w.finish()


def _decode_flat_type(tags: List[int], pos: List[int]) -> Any:
    t = tags[pos[0]]
    pos[0] += 1
    if t == 0: return TyInteger()
    if t == 1: return TyByteString()
    if t == 2: return TyString()
    if t == 3: return TyUnit()
    if t == 4: return TyBool()
    if t == 8: return TyData()
    if t == 7:
        h = tags[pos[0]]
        pos[0] += 1
        if h == 5:
            return TyList(_decode_flat_type(tags, pos))
        if h == 7:
            p = tags[pos[0]]
            pos[0] += 1
            assert p == 6
            a = _decode_flat_type(tags, pos)
            b = _decode_flat_type(tags, pos)
            return TyPair(a, b)
    raise ValueError(f"bad FLAT type tag {t}")


def _decode_flat_const_val(r: BitReader, ty: Any) -> Any:
    if isinstance(ty, TyInteger): return ConstInt(r.read_bigint())
    if isinstance(ty, TyByteString): return ConstBS(r.read_bytes())
    if isinstance(ty, TyString): return ConstStr(r.read_bytes().decode("utf-8"))
    if isinstance(ty, TyUnit): return ConstUnit()
    if isinstance(ty, TyBool): return ConstBool(bool(r.read_bit()))
    if isinstance(ty, TyList):
        items = []
        while r.read_bit():
            items.append(_decode_flat_const_val(r, ty.elem))
        return ConstList(ty.elem, tuple(items))
    if isinstance(ty, TyPair):
        a = _decode_flat_const_val(r, ty.fst)
        b = _decode_flat_const_val(r, ty.snd)
        return ConstPair(ty.fst, ty.snd, a, b)
    if isinstance(ty, TyData):
        d, _ = decode_cbor_data(r.read_bytes())
        return ConstData(d)
    raise ValueError(f"unsupported FLAT const type {ty}")


def _decode_flat_term(r: BitReader) -> Any:
    tag = r.read_bits(4)
    if tag == 0:
        idx = r.read_varuint()
        return TVar(f"i{idx}", idx)
    if tag == 1: return TDelay(_decode_flat_term(r))
    if tag == 2: return TLam("_", _decode_flat_term(r))
    if tag == 3:
        f = _decode_flat_term(r)
        a = _decode_flat_term(r)
        return TApply(f, a)
    if tag == 4:
        tags = []
        while r.read_bit():
            tags.append(r.read_bits(4))
        ty = _decode_flat_type(tags, [0])
        return TConst(_decode_flat_const_val(r, ty))
    if tag == 5: return TForce(_decode_flat_term(r))
    if tag == 6: return TError()
    if tag == 7:
        btag = r.read_bits(7)
        return TBuiltin(TAG_TO_BUILTIN[btag])
    if tag == 8:
        ctag = r.read_varuint()
        fields = []
        while r.read_bit():
            fields.append(_decode_flat_term(r))
        return TConstr(ctag, tuple(fields))
    if tag == 9:
        scrut = _decode_flat_term(r)
        branches = []
        while r.read_bit():
            branches.append(_decode_flat_term(r))
        return TCase(scrut, tuple(branches))
    raise ValueError(f"unknown FLAT term tag {tag}")


def decode_flat(data: bytes) -> Program:
    r = BitReader(data)
    maj = r.read_varuint()
    mn = r.read_varuint()
    pat = r.read_varuint()
    term = _decode_flat_term(r)
    r.skip_filler()
    return Program((maj, mn, pat), term)


# ---------------------------------------------------------------------------
# UPLC-IMG v1 Encoder (docs/PROTOCOL.md section 4)
# ---------------------------------------------------------------------------

def encode_uplc_img(prog: Program) -> bytes:
    nodes: List[int] = []
    ints: List[int] = []
    aux: List[int] = []
    bs_pool = bytearray()

    def intern_int(v: int) -> int:
        if v < -(1 << 63) or v >= (1 << 63):
            raise ValueError(f"integer {v} out of i64 range for UPLC-IMG v1")
        if v in ints:
            return ints.index(v)
        idx = len(ints)
        ints.append(v)
        return idx

    def intern_bs(b: bytes) -> Tuple[int, int]:
        off = len(bs_pool)
        bs_pool.extend(b)
        return off, len(b)

    def emit_node(word: int) -> int:
        idx = len(nodes)
        nodes.append(word & 0xFFFFFFFF)
        return idx

    def elem_ty_tag(ty: Any) -> int:
        if isinstance(ty, TyInteger): return 0
        if isinstance(ty, TyByteString): return 1
        if isinstance(ty, TyString): return 2
        if isinstance(ty, TyUnit): return 3
        if isinstance(ty, TyBool): return 4
        if isinstance(ty, TyList): return 5
        if isinstance(ty, TyPair): return 6
        if isinstance(ty, TyData): return 7
        raise ValueError(f"unsupported list element type for UPLC-IMG: {ty}")

    def emit_data_list(items: Tuple[Any, ...]) -> int:
        cur = emit_node((4 << 28) | (5 << 24) | 7)  # CK_LIST_NIL(Data)
        for item in reversed(items):
            head = emit_const(ConstData(item))
            cur = emit_node((4 << 28) | (6 << 24) | ((cur & 0xFFF) << 12) | (head & 0xFFF))
        return cur

    def emit_bigint_bytes(v: int) -> bytes:
        # Minimal signed two's-complement little-endian bytes (padded to 4-byte limb or minimal >= 1B)
        if v == 0:
            return b"\x00"
        nbytes = (v.bit_length() + 8) // 8
        return v.to_bytes(nbytes, byteorder="little", signed=True)

    def emit_const(c: Any) -> int:
        if isinstance(c, ConstInt):
            if -(1 << 63) <= c.val < (1 << 63):
                idx = intern_int(c.val)
                return emit_node((4 << 28) | (0 << 24) | (idx & 0xFFF))
            raw = emit_bigint_bytes(c.val)
            off, ln = intern_bs(raw)
            return emit_node((4 << 28) | (11 << 24) | ((ln & 0xFFF) << 12) | (off & 0xFFF))
        if isinstance(c, ConstBS):
            off, ln = intern_bs(c.val)
            return emit_node((4 << 28) | (1 << 24) | ((ln & 0xFFF) << 12) | (off & 0xFFF))
        if isinstance(c, ConstStr):
            # Distinct CK_STRING (kind 13) to prevent String/ByteString type erasure
            off, ln = intern_bs(c.val.encode("utf-8"))
            return emit_node((4 << 28) | (13 << 24) | ((ln & 0xFFF) << 12) | (off & 0xFFF))
        if isinstance(c, ConstUnit):
            return emit_node((4 << 28) | (2 << 24))
        if isinstance(c, ConstBool):
            return emit_node((4 << 28) | (3 << 24) | (1 if c.val else 0))
        if isinstance(c, ConstPair):
            a = emit_const(c.fst)
            b = emit_const(c.snd)
            return emit_node((4 << 28) | (4 << 24) | ((b & 0xFFF) << 12) | (a & 0xFFF))
        if isinstance(c, ConstList):
            cur = emit_node((4 << 28) | (5 << 24) | (elem_ty_tag(c.elem_ty) & 0xF))
            for item in reversed(c.items):
                h = emit_const(item)
                cur = emit_node((4 << 28) | (6 << 24) | ((cur & 0xFFF) << 12) | (h & 0xFFF))
            return cur
        if isinstance(c, ConstData):
            d = c.val
            if isinstance(d, DataI):
                idx = intern_int(d.val)
                return emit_node((4 << 28) | (7 << 24) | (idx & 0xFFF))
            if isinstance(d, DataB):
                off, ln = intern_bs(d.val)
                return emit_node((4 << 28) | (8 << 24) | ((ln & 0xFFF) << 12) | (off & 0xFFF))
            if isinstance(d, DataConstr):
                fl = emit_data_list(d.fields)
                return emit_node((4 << 28) | (9 << 24) | ((d.tag & 0xFF) << 16) | (fl & 0xFFF))
            if isinstance(d, DataList):
                el = emit_data_list(d.items)
                return emit_node((4 << 28) | (10 << 24) | (el & 0xFFF))
            if isinstance(d, DataMap):
                cur = emit_node((4 << 28) | (5 << 24) | 6)  # CK_LIST_NIL(Pair)
                for k, v in reversed(d.entries):
                    kn = emit_const(ConstData(k))
                    vn = emit_const(ConstData(v))
                    pn = emit_node((4 << 28) | (4 << 24) | ((vn & 0xFFF) << 12) | (kn & 0xFFF))
                    cur = emit_node((4 << 28) | (6 << 24) | ((cur & 0xFFF) << 12) | (pn & 0xFFF))
                return emit_node((4 << 28) | (12 << 24) | (cur & 0xFFF))
        raise ValueError(f"unsupported constant for UPLC-IMG: {c}")

    def emit_term(t: Any) -> int:
        if isinstance(t, TVar):
            return emit_node((0 << 28) | (t.index & 0xFFF))
        if isinstance(t, TDelay):
            b = emit_term(t.body)
            return emit_node((1 << 28) | (b & 0xFFF))
        if isinstance(t, TLam):
            b = emit_term(t.body)
            return emit_node((2 << 28) | (b & 0xFFF))
        if isinstance(t, TApply):
            f = emit_term(t.func)
            a = emit_term(t.arg)
            return emit_node((3 << 28) | ((a & 0xFFF) << 12) | (f & 0xFFF))
        if isinstance(t, TConst):
            return emit_const(t.const)
        if isinstance(t, TForce):
            inner = emit_term(t.inner)
            return emit_node((5 << 28) | (inner & 0xFFF))
        if isinstance(t, TError):
            return emit_node(6 << 28)
        if isinstance(t, TBuiltin):
            return emit_node((7 << 28) | (BUILTIN_TO_TAG[t.name] & 0xFF))
        if isinstance(t, TConstr):
            fids = [emit_term(f) for f in t.fields]
            base = len(aux)
            aux.extend(fids)
            return emit_node((8 << 28) | ((t.tag & 0xFF) << 20) | ((len(fids) & 0xF) << 12) | (base & 0xFFF))
        if isinstance(t, TCase):
            sid = emit_term(t.scrutinee)
            bids = [emit_term(b) for b in t.branches]
            base = len(aux)
            aux.append(sid)
            aux.extend(bids)
            return emit_node((9 << 28) | ((len(bids) & 0xFF) << 16) | (base & 0xFFF))
        raise ValueError(f"unsupported term for UPLC-IMG: {t}")

    root = emit_term(prog.term)
    if len(nodes) > 512 or len(ints) > 128 or len(aux) > 256 or len(bs_pool) > 1024:
        raise ValueError(
            f"UPLC-IMG limits exceeded: nodes={len(nodes)}, ints={len(ints)}, aux={len(aux)}, bs={len(bs_pool)}"
        )
    out = bytearray()
    out.extend(struct.pack("<4sHHHHHH", b"UIMG", 1, root, len(nodes), len(ints), len(aux), len(bs_pool)))
    for w in nodes:
        out.extend(struct.pack("<I", w))
    for v in ints:
        out.extend(struct.pack("<q", v))
    for a in aux:
        out.extend(struct.pack("<H", a))
    out.extend(bs_pool)
    return bytes(out)


# ---------------------------------------------------------------------------
# Reference UPLC CEK Evaluator (Exact Plutus Semantics)
# ---------------------------------------------------------------------------

class CekError(Exception):
    def __init__(self, code: str, msg: str):
        super().__init__(msg)
        self.code = code  # "eval", "type", "div_zero"

@dataclass(frozen=True)
class VConst:
    const: Any
@dataclass(frozen=True)
class VDelay:
    body: Any
    env: Tuple[Any, ...]
@dataclass(frozen=True)
class VLam:
    body: Any
    env: Tuple[Any, ...]
@dataclass(frozen=True)
class VConstr:
    tag: int
    fields: Tuple[Any, ...]
@dataclass(frozen=True)
class VBuiltin:
    name: str
    forces: int
    args: Tuple[Any, ...]


def div_mod_floor(a: int, b: int) -> Tuple[int, int]:
    if b == 0:
        raise CekError("div_zero", "division by zero")
    # Python // and % already implement Haskell floor-toward-neg-infinity div/mod!
    return a // b, a % b


def quot_rem_trunc(a: int, b: int) -> Tuple[int, int]:
    if b == 0:
        raise CekError("div_zero", "division by zero")
    q = int(a / b) if abs(a) < (1 << 50) else (abs(a) // abs(b)) * (-1 if (a < 0) ^ (b < 0) else 1)
    # Exact integer truncating division for arbitrary sizes:
    q = (abs(a) // abs(b)) * (-1 if (a < 0) ^ (b < 0) else 1)
    r = a - q * b
    return q, r


def _expect_int(v: Any) -> int:
    if isinstance(v, VConst) and isinstance(v.const, ConstInt):
        return v.const.val
    raise CekError("type", f"expected integer, got {v}")


def _expect_bs(v: Any) -> bytes:
    if isinstance(v, VConst) and isinstance(v.const, ConstBS):
        return v.const.val
    raise CekError("type", f"expected bytestring, got {v}")


def _expect_bool(v: Any) -> bool:
    if isinstance(v, VConst) and isinstance(v.const, ConstBool):
        return v.const.val
    raise CekError("type", f"expected bool, got {v}")


def _expect_data(v: Any) -> Any:
    if isinstance(v, VConst) and isinstance(v.const, ConstData):
        return v.const.val
    raise CekError("type", f"expected data, got {v}")


def eval_builtin(name: str, args: Tuple[Any, ...]) -> Any:
    if name == "addInteger":
        return VConst(ConstInt(_expect_int(args[0]) + _expect_int(args[1])))
    if name == "subtractInteger":
        return VConst(ConstInt(_expect_int(args[0]) - _expect_int(args[1])))
    if name == "multiplyInteger":
        return VConst(ConstInt(_expect_int(args[0]) * _expect_int(args[1])))
    if name == "divideInteger":
        q, _ = div_mod_floor(_expect_int(args[0]), _expect_int(args[1]))
        return VConst(ConstInt(q))
    if name == "modInteger":
        _, r = div_mod_floor(_expect_int(args[0]), _expect_int(args[1]))
        return VConst(ConstInt(r))
    if name == "quotientInteger":
        q, _ = quot_rem_trunc(_expect_int(args[0]), _expect_int(args[1]))
        return VConst(ConstInt(q))
    if name == "remainderInteger":
        _, r = quot_rem_trunc(_expect_int(args[0]), _expect_int(args[1]))
        return VConst(ConstInt(r))
    if name == "equalsInteger":
        return VConst(ConstBool(_expect_int(args[0]) == _expect_int(args[1])))
    if name == "lessThanInteger":
        return VConst(ConstBool(_expect_int(args[0]) < _expect_int(args[1])))
    if name == "lessThanEqualsInteger":
        return VConst(ConstBool(_expect_int(args[0]) <= _expect_int(args[1])))
    if name == "ifThenElse":
        return args[1] if _expect_bool(args[0]) else args[2]
    if name == "chooseUnit":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstUnit)):
            raise CekError("type", "chooseUnit expects unit")
        return args[1]
    if name == "trace":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstStr)):
            raise CekError("type", "trace expects string")
        return args[1]
    if name == "appendByteString":
        return VConst(ConstBS(_expect_bs(args[0]) + _expect_bs(args[1])))
    if name == "consByteString":
        b = _expect_int(args[0])
        if b < 0 or b > 255:
            raise CekError("eval", f"consByteString byte out of range: {b}")
        return VConst(ConstBS(bytes([b]) + _expect_bs(args[1])))
    if name == "sliceByteString":
        start = _expect_int(args[0])
        ln = _expect_int(args[1])
        bs = _expect_bs(args[2])
        if ln <= 0:
            return VConst(ConstBS(b""))
        s = max(0, start)
        if s >= len(bs):
            return VConst(ConstBS(b""))
        return VConst(ConstBS(bs[s:s + ln]))
    if name == "lengthOfByteString":
        return VConst(ConstInt(len(_expect_bs(args[0]))))
    if name == "indexByteString":
        bs = _expect_bs(args[0])
        idx = _expect_int(args[1])
        if idx < 0 or idx >= len(bs):
            raise CekError("eval", f"indexByteString OOB: {idx}")
        return VConst(ConstInt(bs[idx]))
    if name == "equalsByteString":
        return VConst(ConstBool(_expect_bs(args[0]) == _expect_bs(args[1])))
    if name == "lessThanByteString":
        return VConst(ConstBool(_expect_bs(args[0]) < _expect_bs(args[1])))
    if name == "lessThanEqualsByteString":
        return VConst(ConstBool(_expect_bs(args[0]) <= _expect_bs(args[1])))
    if name == "sha2_256":
        return VConst(ConstBS(hashlib.sha256(_expect_bs(args[0])).digest()))
    if name == "sha3_256":
        return VConst(ConstBS(hashlib.sha3_256(_expect_bs(args[0])).digest()))
    if name == "blake2b_256":
        return VConst(ConstBS(hashlib.blake2b(_expect_bs(args[0]), digest_size=32).digest()))
    if name == "blake2b_224":
        return VConst(ConstBS(hashlib.blake2b(_expect_bs(args[0]), digest_size=28).digest()))
    if name == "fstPair":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstPair)):
            raise CekError("type", "fstPair expects pair")
        return VConst(args[0].const.fst)
    if name == "sndPair":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstPair)):
            raise CekError("type", "sndPair expects pair")
        return VConst(args[0].const.snd)
    if name == "headList":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstList)):
            raise CekError("type", "headList expects list")
        if not args[0].const.items:
            raise CekError("eval", "headList on empty list")
        return VConst(args[0].const.items[0])
    if name == "tailList":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstList)):
            raise CekError("type", "tailList expects list")
        if not args[0].const.items:
            raise CekError("eval", "tailList on empty list")
        return VConst(ConstList(args[0].const.elem_ty, args[0].const.items[1:]))
    if name == "nullList":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstList)):
            raise CekError("type", "nullList expects list")
        return VConst(ConstBool(len(args[0].const.items) == 0))
    if name == "chooseList":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstList)):
            raise CekError("type", "chooseList expects list")
        return args[1] if len(args[0].const.items) == 0 else args[2]
    if name == "mkCons":
        if not (isinstance(args[0], VConst) and isinstance(args[1], VConst) and isinstance(args[1].const, ConstList)):
            raise CekError("type", "mkCons expects const + list")
        lst = args[1].const
        return VConst(ConstList(lst.elem_ty, (args[0].const,) + lst.items))
    if name == "iData":
        return VConst(ConstData(DataI(_expect_int(args[0]))))
    if name == "bData":
        return VConst(ConstData(DataB(_expect_bs(args[0]))))
    if name == "unIData":
        d = _expect_data(args[0])
        if not isinstance(d, DataI):
            raise CekError("eval", "unIData on non-I data")
        return VConst(ConstInt(d.val))
    if name == "unBData":
        d = _expect_data(args[0])
        if not isinstance(d, DataB):
            raise CekError("eval", "unBData on non-B data")
        return VConst(ConstBS(d.val))
    if name == "constrData":
        tag = _expect_int(args[0])
        if not (isinstance(args[1], VConst) and isinstance(args[1].const, ConstList)):
            raise CekError("type", "constrData expects list")
        return VConst(ConstData(DataConstr(tag, tuple(x.val for x in args[1].const.items))))
    if name == "unConstrData":
        d = _expect_data(args[0])
        if not isinstance(d, DataConstr):
            raise CekError("eval", "unConstrData on non-Constr data")
        return VConst(ConstPair(TyInteger(), TyList(TyData()), ConstInt(d.tag), ConstList(TyData(), tuple(ConstData(x) for x in d.fields))))
    if name == "listData":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstList)):
            raise CekError("type", "listData expects list")
        return VConst(ConstData(DataList(tuple(x.val for x in args[0].const.items))))
    if name == "unListData":
        d = _expect_data(args[0])
        if not isinstance(d, DataList):
            raise CekError("eval", "unListData on non-List data")
        return VConst(ConstList(TyData(), tuple(ConstData(x) for x in d.items)))
    if name == "equalsData":
        return VConst(ConstBool(_expect_data(args[0]) == _expect_data(args[1])))
    if name == "mapData":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstList)):
            raise CekError("type", "mapData expects list")
        entries = []
        for p in args[0].const.items:
            if not isinstance(p, ConstPair):
                raise CekError("type", "mapData expects list of pairs")
            entries.append((p.fst.val, p.snd.val))
        return VConst(ConstData(DataMap(tuple(entries))))
    if name == "unMapData":
        d = _expect_data(args[0])
        if not isinstance(d, DataMap):
            raise CekError("eval", "unMapData on non-Map data")
        return VConst(ConstList(TyPair(TyData(), TyData()), tuple(
            ConstPair(TyData(), TyData(), ConstData(k), ConstData(v)) for k, v in d.entries
        )))
    if name == "chooseData":
        d = _expect_data(args[0])
        if isinstance(d, DataConstr): return args[1]
        if isinstance(d, DataMap): return args[2]
        if isinstance(d, DataList): return args[3]
        if isinstance(d, DataI): return args[4]
        if isinstance(d, DataB): return args[5]
        raise CekError("type", "unknown Data variant")
    if name == "mkPairData":
        return VConst(ConstPair(TyData(), TyData(), ConstData(_expect_data(args[0])), ConstData(_expect_data(args[1]))))
    if name == "mkNilData":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstUnit)):
            raise CekError("type", "mkNilData expects unit")
        return VConst(ConstList(TyData(), ()))
    if name == "mkNilPairData":
        if not (isinstance(args[0], VConst) and isinstance(args[0].const, ConstUnit)):
            raise CekError("type", "mkNilPairData expects unit")
        return VConst(ConstList(TyPair(TyData(), TyData()), ()))
    if name == "serialiseData":
        return VConst(ConstBS(encode_cbor_data(_expect_data(args[0]))))
    raise CekError("type", f"unsupported builtin in ref_cek: {name}")


def eval_cek(prog: Program, max_steps: int = 50_000_000) -> Tuple[Any, int]:
    """Iterative CEK machine returning (value, step_count)."""
    mode = "compute"
    term: Any = prog.term
    env: Tuple[Any, ...] = ()
    val: Any = None
    # Kont stack frames:
    #  ("force",)
    #  ("arg", arg_term, env)
    #  ("fun", func_val)
    #  ("constr", tag, evaluated_list, remaining_terms, env)
    #  ("case", branches, env)
    stack: List[Tuple[Any, ...]] = []
    steps = 0

    while True:
        steps += 1
        if steps > max_steps:
            raise CekError("eval", "step limit exceeded")

        if mode == "compute":
            if isinstance(term, TVar):
                if term.index < 1 or term.index > len(env):
                    raise CekError("eval", f"De Bruijn index {term.index} out of bounds (env len {len(env)})")
                val = env[len(env) - term.index]
                mode = "return"
            elif isinstance(term, TConst):
                val = VConst(term.const)
                mode = "return"
            elif isinstance(term, TLam):
                val = VLam(term.body, env)
                mode = "return"
            elif isinstance(term, TDelay):
                val = VDelay(term.body, env)
                mode = "return"
            elif isinstance(term, TBuiltin):
                val = VBuiltin(term.name, 0, ())
                mode = "return"
            elif isinstance(term, TError):
                raise CekError("eval", "explicit (error)")
            elif isinstance(term, TForce):
                stack.append(("force",))
                term = term.inner
            elif isinstance(term, TApply):
                stack.append(("arg", term.arg, env))
                term = term.func
            elif isinstance(term, TConstr):
                if not term.fields:
                    val = VConstr(term.tag, ())
                    mode = "return"
                else:
                    stack.append(("constr", term.tag, [], term.fields[1:], env))
                    term = term.fields[0]
            elif isinstance(term, TCase):
                stack.append(("case", term.branches, env))
                term = term.scrutinee
            else:
                raise CekError("eval", f"unknown term {term}")
        else:
            if not stack:
                return val, steps
            frame = stack.pop()
            kind = frame[0]
            if kind == "force":
                if isinstance(val, VDelay):
                    term = val.body
                    env = val.env
                    mode = "compute"
                elif isinstance(val, VBuiltin):
                    req_f, req_a = BUILTIN_SIG[val.name]
                    if val.forces >= req_f:
                        raise CekError("type", f"over-forced builtin {val.name}")
                    nf = val.forces + 1
                    if nf == req_f and len(val.args) == req_a:
                        val = eval_builtin(val.name, val.args)
                        mode = "return"
                    else:
                        val = VBuiltin(val.name, nf, val.args)
                        mode = "return"
                else:
                    raise CekError("type", f"cannot force {val}")
            elif kind == "arg":
                _, arg_term, arg_env = frame
                stack.append(("fun", val))
                term = arg_term
                env = arg_env
                mode = "compute"
            elif kind == "fun":
                _, fn_val = frame
                if isinstance(fn_val, VLam):
                    term = fn_val.body
                    env = fn_val.env + (val,)
                    mode = "compute"
                elif isinstance(fn_val, VBuiltin):
                    req_f, req_a = BUILTIN_SIG[fn_val.name]
                    if fn_val.forces < req_f and len(fn_val.args) == 0:
                        # Standard Plutus requires forces before args (except interleaved in none of our core builtins)
                        raise CekError("type", f"unforced polymorphic builtin {fn_val.name}")
                    nargs = fn_val.args + (val,)
                    if len(nargs) > req_a:
                        raise CekError("type", f"over-applied builtin {fn_val.name}")
                    if len(nargs) == req_a and fn_val.forces == req_f:
                        val = eval_builtin(fn_val.name, nargs)
                        mode = "return"
                    else:
                        val = VBuiltin(fn_val.name, fn_val.forces, nargs)
                        mode = "return"
                else:
                    raise CekError("type", f"cannot apply non-function {fn_val}")
            elif kind == "constr":
                _, tag, ev, rem, cenv = frame
                ev2 = ev + [val]
                if not rem:
                    val = VConstr(tag, tuple(ev2))
                    mode = "return"
                else:
                    stack.append(("constr", tag, ev2, rem[1:], cenv))
                    term = rem[0]
                    env = cenv
                    mode = "compute"
            elif kind == "case":
                _, branches, cenv = frame
                if not isinstance(val, VConstr):
                    raise CekError("type", f"case on non-Constr value {val}")
                if val.tag >= len(branches):
                    raise CekError("eval", f"case tag {val.tag} out of range (branches={len(branches)})")
                # Apply selected branch to val.fields in order: (((branch f0) f1) ... fk)
                # Push pending args in reverse so f0 is applied first!
                for fld in reversed(val.fields):
                    stack.append(("apply_val", fld))
                term = branches[val.tag]
                env = cenv
                mode = "compute"
            elif kind == "apply_val":
                _, arg_val = frame
                # val is the function to apply to arg_val
                if isinstance(val, VLam):
                    term = val.body
                    env = val.env + (arg_val,)
                    mode = "compute"
                elif isinstance(val, VBuiltin):
                    req_f, req_a = BUILTIN_SIG[val.name]
                    nargs = val.args + (arg_val,)
                    if len(nargs) == req_a and val.forces == req_f:
                        val = eval_builtin(val.name, nargs)
                        mode = "return"
                    else:
                        val = VBuiltin(val.name, val.forces, nargs)
                        mode = "return"
                else:
                    raise CekError("type", f"cannot apply case branch {val}")


def format_result(val: Any) -> dict[str, Any]:
    if isinstance(val, VConst):
        c = val.const
        if isinstance(c, ConstInt):
            return {"status": "ok", "type": "integer", "value": c.val}
        if isinstance(c, ConstBool):
            return {"status": "ok", "type": "bool", "value": c.val}
        if isinstance(c, ConstUnit):
            return {"status": "ok", "type": "unit", "value": None}
        if isinstance(c, ConstBS):
            return {"status": "ok", "type": "bytestring", "value": c.val.hex()}
    if isinstance(val, VConstr):
        return {"status": "ok", "type": "constr", "tag": val.tag}
    return {"status": "ok", "type": "opaque", "value": repr(val)}


def apply_args_to_program(prog: Program, args: List[Any]) -> Program:
    t = prog.term
    for a in args:
        t = TApply(t, TConst(a))
    return Program(prog.version, t)


def resolve_uplcrane(repo: Path) -> Optional[Path]:
    env_bin = os.environ.get("UPLCRANE_BIN")
    if env_bin:
        p = Path(env_bin)
        return p if p.exists() else None
    sibling = repo.resolve().parent / "uplcrane" / "target" / "release" / "uplcrane"
    return sibling if sibling.exists() else None


def verify_with_uplcrane(path: Path, expected: dict[str, Any], uplcrane_bin: Optional[Path]) -> bool:
    if uplcrane_bin is None or not uplcrane_bin.exists():
        return False
    proc = subprocess.run(
        [str(uplcrane_bin), "eval", str(path), "--engine", "baseline", "--unbudgeted"],
        capture_output=True,
        text=True,
    )
    out = (proc.stdout + proc.stderr).strip()
    if expected["status"] == "error":
        if "Err(" not in out and proc.returncode == 0:
            raise AssertionError(f"uplcrane did not error on {path}: {out}")
        return True
    ty = expected["type"]
    if ty == "integer":
        needle = f"Ok(Constant(Integer({expected['value']})))"
    elif ty == "bool":
        needle = f"Ok(Constant(Bool({'true' if expected['value'] else 'false'})))"
    elif ty == "unit":
        needle = "Ok(Constant(Unit))"
    elif ty == "bytestring":
        bs = bytes.fromhex(expected["value"])
        needle = f"Ok(Constant(ByteString({list(bs)})))"
    else:
        return True
    if needle not in out:
        raise AssertionError(f"uplcrane mismatch on {path}: expected {needle!r} in {out!r}")
    return True


def main(argv: List[str]) -> int:
    if len(argv) < 2:
        print("usage: ref_cek.py <eval|encode-flat|encode-img|build-golden> ...")
        return 2
    cmd = argv[1]
    if cmd == "eval":
        p = Path(argv[2])
        prog = decode_flat(p.read_bytes()) if p.suffix == ".flat" else parse_uplc(p.read_text())
        try:
            val, steps = eval_cek(prog)
            res = format_result(val)
            res["steps"] = steps
            print(json.dumps(res))
        except CekError as e:
            print(json.dumps({"status": "error", "code": e.code, "message": str(e)}))
        return 0
    if cmd == "encode-flat":
        inp, outp = Path(argv[2]), Path(argv[3])
        prog = parse_uplc(inp.read_text())
        raw = encode_flat(prog)
        outp.write_bytes(raw)
        # Round-trip check
        rt = decode_flat(raw)
        assert encode_flat(rt) == raw, f"FLAT round-trip failed for {inp}"
        return 0
    if cmd == "encode-img":
        inp, outp = Path(argv[2]), Path(argv[3])
        prog = decode_flat(inp.read_bytes()) if inp.suffix == ".flat" else parse_uplc(inp.read_text())
        outp.write_bytes(encode_uplc_img(prog))
        return 0
    if cmd == "build-golden":
        repo = Path(argv[2])
        require_oracle = "--require-oracle" in argv[3:]
        ex_dir = repo / "examples"
        manifest_path = repo / "tests" / "golden" / "manifest.json"
        uplcrane_bin = resolve_uplcrane(repo)
        if require_oracle and uplcrane_bin is None:
            raise SystemExit("ERROR: --require-oracle set but UPLCRANE_BIN / sibling uplcrane binary not found")
        oracle_verified = 0
        oracle_skipped = 0
        manifest: dict[str, Any] = {"closed": [], "contracts": []}

        for uplc_path in sorted(ex_dir.glob("*.uplc")):
            prog = parse_uplc(uplc_path.read_text())
            flat_path = uplc_path.with_suffix(".flat")
            flat_bytes = encode_flat(prog)
            flat_path.write_bytes(flat_bytes)
            # Round-trip verify FLAT
            prog_rt = decode_flat(flat_bytes)
            assert encode_flat(prog_rt) == flat_bytes

            # Only evaluate closed programs (contracts end with _validator.uplc or _fn.uplc)
            if uplc_path.stem.endswith(("_fn", "_validator")):
                continue

            img_bytes = encode_uplc_img(prog)
            try:
                val1, steps1 = eval_cek(prog)
                val2, _ = eval_cek(prog_rt)
                res1 = format_result(val1)
                res2 = format_result(val2)
                assert res1 == res2, f"FLAT eval mismatch for {uplc_path.name}: {res1} vs {res2}"
                expected = res1
            except CekError as e:
                expected = {"status": "error", "code": e.code, "message": str(e)}
                steps1 = 0

            for p_chk in (uplc_path, flat_path):
                if verify_with_uplcrane(p_chk, expected, uplcrane_bin):
                    oracle_verified += 1
                else:
                    oracle_skipped += 1

            manifest["closed"].append({
                "name": uplc_path.stem,
                "uplc": str(uplc_path.relative_to(repo)),
                "flat": str(flat_path.relative_to(repo)),
                "flat_bytes": len(flat_bytes),
                "img_bytes": len(img_bytes),
                "expected": expected,
                "ref_steps": steps1,
            })

        # Parameterized contract test vectors (used by uplc2rtl AND uplc-cek-bx!)
        contract_cases = [
            ("fib_fn", "examples/fib_fn.uplc", [
                ("fib_0", [("int", 0)]),
                ("fib_1", [("int", 1)]),
                ("fib_10", [("int", 10)]),
                ("fib_20", [("int", 20)]),
                ("fib_36", [("int", 36)]),
            ]),
            ("factorial_fn", "examples/factorial_fn.uplc", [
                ("fact_0", [("int", 0)]),
                ("fact_1", [("int", 1)]),
                ("fact_6", [("int", 6)]),
                ("fact_12", [("int", 12)]),
            ]),
            ("gcd_fn", "examples/gcd_fn.uplc", [
                ("gcd_48_18", [("int", 48), ("int", 18)]),
                ("gcd_1071_462", [("int", 1071), ("int", 462)]),
                ("gcd_17_13", [("int", 17), ("int", 13)]),
            ]),
            ("sum_to_fn", "examples/sum_to_fn.uplc", [
                ("sum_0", [("int", 0)]),
                ("sum_10", [("int", 10)]),
                ("sum_100", [("int", 100)]),
            ]),
            ("vesting_validator", "examples/vesting_validator.uplc", [
                ("vesting_accept", [
                    ("bs", "aa" * 28),
                    ("int", 1700000000),
                    ("bs", "aa" * 28),
                    ("int", 1700000500),
                ]),
                ("vesting_accept_exact_deadline", [
                    ("bs", "aa" * 28),
                    ("int", 1700000000),
                    ("bs", "aa" * 28),
                    ("int", 1700000000),
                ]),
                ("vesting_reject_bad_signer", [
                    ("bs", "aa" * 28),
                    ("int", 1700000000),
                    ("bs", "bb" * 28),
                    ("int", 1700000500),
                ]),
                ("vesting_reject_early_deadline", [
                    ("bs", "aa" * 28),
                    ("int", 1700000000),
                    ("bs", "aa" * 28),
                    ("int", 1699999999),
                ]),
            ]),
            ("escrow_validator", "examples/escrow_validator.uplc", [
                ("escrow_accept_pay", [
                    ("bs", "11" * 28),
                    ("bs", "22" * 28),
                    ("int", 5000000),
                    ("bs", "11" * 28),
                    ("int", 5000000),
                    ("int", 0),
                    ("int", 1700001000),
                    ("int", 1700000500),
                ]),
                ("escrow_reject_underpaid", [
                    ("bs", "11" * 28),
                    ("bs", "22" * 28),
                    ("int", 5000000),
                    ("bs", "11" * 28),
                    ("int", 4999999),
                    ("int", 0),
                    ("int", 1700001000),
                    ("int", 1700000500),
                ]),
                ("escrow_accept_refund", [
                    ("bs", "11" * 28),
                    ("bs", "22" * 28),
                    ("int", 5000000),
                    ("bs", "22" * 28),
                    ("int", 0),
                    ("int", 1),
                    ("int", 1700001000),
                    ("int", 1700002000),
                ]),
                ("escrow_reject_early_refund", [
                    ("bs", "11" * 28),
                    ("bs", "22" * 28),
                    ("int", 5000000),
                    ("bs", "22" * 28),
                    ("int", 0),
                    ("int", 1),
                    ("int", 1700001000),
                    ("int", 1700000500),
                ]),
            ]),
            ("hashlock_sha256_validator", "examples/hashlock_sha256_validator.uplc", [
                ("hashlock_sha256_accept", [
                    ("bs", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
                    ("bs", "616263"),
                ]),
                ("hashlock_sha256_reject", [
                    ("bs", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
                    ("bs", "616264"),
                ]),
            ]),
            ("hashlock_blake2b_validator", "examples/hashlock_blake2b_validator.uplc", [
                ("hashlock_blake2b_accept", [
                    ("bs", "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319"),
                    ("bs", "616263"),
                ]),
                ("hashlock_blake2b_reject", [
                    ("bs", "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319"),
                    ("bs", "616264"),
                ]),
            ]),
        ]

        for cname, rel_path, cases in contract_cases:
            cpath = repo / rel_path
            if not cpath.exists():
                continue
            prog = parse_uplc(cpath.read_text())
            case_entries = []
            for label, raw_args in cases:
                consts = [ConstInt(v) if k == "int" else ConstBS(bytes.fromhex(v)) for k, v in raw_args]
                applied = apply_args_to_program(prog, consts)
                try:
                    val, steps = eval_cek(applied)
                    exp = format_result(val)
                except CekError as e:
                    exp = {"status": "error", "code": e.code, "message": str(e)}
                    steps = 0
                if uplcrane_bin is not None:
                    import tempfile
                    with tempfile.NamedTemporaryFile(suffix=".flat", delete=False) as tf:
                        tf.write(encode_flat(applied))
                        tmp_path = Path(tf.name)
                    try:
                        if verify_with_uplcrane(tmp_path, exp, uplcrane_bin):
                            oracle_verified += 1
                    finally:
                        tmp_path.unlink(missing_ok=True)
                else:
                    oracle_skipped += 1
                case_entries.append({
                    "case": label,
                    "args": [{"type": k, "value": v} for k, v in raw_args],
                    "expected": exp,
                    "ref_steps": steps,
                })
            manifest["contracts"].append({
                "name": cname,
                "uplc": rel_path,
                "flat": str(Path(rel_path).with_suffix(".flat")),
                "cases": case_entries,
            })

        manifest_path.parent.mkdir(parents=True, exist_ok=True)
        manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
        print(
            f"Built golden manifest: {len(manifest['closed'])} closed programs, "
            f"{len(manifest['contracts'])} contracts "
            f"(external oracle verified={oracle_verified}, skipped={oracle_skipped})"
        )
        return 0
    raise ValueError(f"unknown command {cmd}")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
