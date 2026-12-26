//! Protocol v1. All offsets below are relative to the start of the payload.
use crate::Result;
use std::io::Read;

pub const PING: u8 = 1;
pub const INFO: u8 = 2;
pub const RESET: u8 = 3;
pub const LOAD: u8 = 4;
pub const EXEC: u8 = 5;
pub const STREAM: u8 = 6;
pub const CAP_LOADABLE: u32 = 1;
const MAX_PAYLOAD: usize = 512;

fn crc16(data: &[u8]) -> u16 {
    let mut crc = 0xffffu16;
    for b in data {
        crc ^= u16::from(*b) << 8;
        for _ in 0..8 {
            crc = (crc << 1) ^ if crc & 0x8000 != 0 { 0x1021 } else { 0 };
        }
    }
    crc
}

pub fn frame(kind: u8, payload: &[u8]) -> Result<Vec<u8>> {
    if payload.len() > MAX_PAYLOAD {
        return Err("frame exceeds 512 bytes of payload".into());
    }
    match kind {
        PING if payload.len() > 64 => return Err("ping text exceeds 64 bytes".into()),
        LOAD if payload.len() < 2 => return Err("missing LOAD offset".into()),
        STREAM if payload.len() < 4 || payload[2] & !3 != 0 => {
            return Err("invalid STREAM header".into())
        }
        _ => (),
    }
    let mut data = vec![b'U', b'P', kind];
    data.extend((payload.len() as u16).to_le_bytes());
    data.extend(payload);
    data.extend(crc16(&data[2..]).to_le_bytes());
    Ok(data)
}

// pq_xip_engine takes the builtin ID as the first Int64 EXEC argument.
// Check it and the entire sequence range before starting the engine.
pub fn stream_chunks<'a>(
    args: &[u8],
    bytes: &'a [u8],
) -> Result<impl Iterator<Item = Vec<u8>> + 'a> {
    let &[0, 1..=16, 1, id, 0, 0, 0, 0, 0, 0, 0, ..] = args else {
        return Err("--stream requires a first argument of int:BUILTIN_ID (0..255)".into());
    };
    const CHUNK: usize = MAX_PAYLOAD - 4;
    const FIRST: u8 = 1;
    const FINAL: u8 = 2;
    let count = bytes.len().div_ceil(CHUNK).max(1);
    if count > usize::from(u16::MAX) + 1 {
        return Err("stream exceeds 65536 chunks".into());
    }
    Ok((0..count).map(move |seq| {
        let start = seq * CHUNK;
        let mut payload = (seq as u16).to_le_bytes().to_vec();
        let first = if seq == 0 { FIRST } else { 0 };
        let last = if seq + 1 == count { FINAL } else { 0 };
        payload.extend([first | last, id]);
        payload.extend(&bytes[start..bytes.len().min(start + CHUNK)]);
        payload
    }))
}

fn word(data: &[u8], i: usize) -> u16 {
    u16::from_le_bytes([data[i], data[i + 1]])
}

pub fn response(input: &mut impl Read, command: u8, request: &[u8]) -> Result<Vec<u8>> {
    let mut header = [0; 5];
    input.read_exact(&mut header)?;
    let len = word(&header, 3) as usize;
    if &header[..2] != b"UP" || len > MAX_PAYLOAD {
        return Err("invalid response magic or length".into());
    }
    let mut body = header[2..].to_vec();
    body.resize(3 + len + 2, 0);
    input.read_exact(&mut body[3..])?;
    if crc16(&body[..3 + len]) != word(&body, 3 + len) {
        return Err("response CRC mismatch".into());
    }
    let payload = &body[3..3 + len];
    if header[2] == 0xff {
        return Err(match payload {
            [1] => "ERR_BAD_CRC",
            [2] => "ERR_BAD_CMD",
            [3] => "ERR_BAD_LEN",
            [4] => "ERR_BUSY",
            [5] => "ERR_LOAD_OVERFLOW",
            [6] => "ERR_UNSUPPORTED",
            _ => "invalid RSP_ERROR",
        }
        .into());
    }
    let expected = match command {
        PING => 0x81,
        INFO => 0x82,
        RESET | LOAD | STREAM => 0x80,
        EXEC => 0x85,
        _ => return Err("unknown command".into()),
    };
    if header[2] != expected {
        return Err(format!("unexpected response 0x{:02x}", header[2]).into());
    }
    match command {
        PING if payload != request => return Err("ping echo mismatch".into()),
        RESET if !payload.is_empty() => return Err("invalid RESET reply".into()),
        LOAD | STREAM => {
            let header = if command == LOAD { 2 } else { 4 };
            if request.len() < header || payload.len() != 4 {
                return Err("invalid transfer acknowledgement length".into());
            }
            let count = (request.len() - header) as u16;
            let base = word(request, 0);
            // LOAD returns the next offset. STREAM echoes the sequence number.
            let expected = if command == LOAD {
                base.checked_add(count).ok_or("LOAD offset overflow")?
            } else {
                base
            };
            if word(payload, 0) != expected || word(payload, 2) != count {
                return Err("incorrect transfer acknowledgement".into());
            }
        }
        _ => (),
    }
    Ok(payload.to_vec())
}

pub fn args(specs: &[String]) -> Result<Vec<u8>> {
    if specs.is_empty() {
        return Ok(vec![]);
    }
    let mut data = vec![0, 0];
    for part in specs.join(" ").split(',') {
        if part.trim().is_empty() {
            return Err("empty argument".into());
        }
        for arg in part.split_whitespace() {
            if data[1] == 16 {
                return Err("maximum 16 arguments".into());
            }
            data[1] += 1;
            match arg {
                "unit" => data.push(3),
                "bool:true" => data.extend([2, 1]),
                "bool:false" => data.extend([2, 0]),
                _ if arg.starts_with("int:") => {
                    data.push(1);
                    data.extend(arg[4..].parse::<i64>()?.to_le_bytes());
                }
                _ if arg.starts_with("bs:") => {
                    let hex = &arg[3..];
                    if hex.len() % 2 != 0 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
                        return Err("expected even-length hexadecimal bytes".into());
                    }
                    data.push(4);
                    data.extend(u16::try_from(hex.len() / 2)?.to_le_bytes());
                    for i in (0..hex.len()).step_by(2) {
                        data.push(u8::from_str_radix(&hex[i..i + 2], 16)?);
                    }
                }
                _ => return Err(format!("invalid argument {arg}").into()),
            }
            if data.len() > MAX_PAYLOAD {
                return Err("arguments exceed 512 bytes".into());
            }
        }
    }
    Ok(data)
}

pub struct Info {
    pub design_id: String,
    pub build_tag: String,
    pub clk_mhz: u8,
    pub bram_kb: u16,
    pub lut_est: u16,
    pub max_prog_bytes: u16,
    pub caps: u32,
}

pub fn info(p: &[u8]) -> Result<Info> {
    if p.len() != 32 || p[16] != 1 || p[17] == 0 || p[28..] != [0; 4] {
        return Err("invalid or incompatible RSP_INFO v1".into());
    }
    fn name(s: &[u8]) -> Result<String> {
        let s = std::str::from_utf8(s)?.trim_end_matches(['\0', ' ']);
        if !s.bytes().all(|c| (32..=126).contains(&c)) {
            return Err("invalid INFO string".into());
        }
        Ok(s.to_owned())
    }
    Ok(Info {
        design_id: name(&p[..8])?,
        build_tag: name(&p[8..16])?,
        clk_mhz: p[17],
        bram_kb: word(p, 18),
        lut_est: word(p, 20),
        max_prog_bytes: word(p, 22),
        caps: u32::from_le_bytes(p[24..28].try_into()?),
    })
}

// Accumulate the magnitude in decimal digits. For negative values the one's
// complement encodes abs(x)-1, including at the signed 512-bit boundary.
fn decimal(bytes: &[u8]) -> String {
    let negative = bytes[bytes.len() - 1] >= 128;
    let mut digits = vec![0u8];
    for &byte in bytes.iter().rev() {
        let mut carry = u16::from(if negative { !byte } else { byte });
        for d in &mut digits {
            carry += u16::from(*d) * 256;
            *d = (carry % 10) as u8;
            carry /= 10;
        }
        while carry > 0 {
            digits.push((carry % 10) as u8);
            carry /= 10;
        }
    }
    if negative {
        let mut i = 0;
        while digits.get(i) == Some(&9) {
            digits[i] = 0;
            i += 1;
        }
        if i == digits.len() {
            digits.push(1);
        } else {
            digits[i] += 1;
        }
    }
    let mut s = String::from(if negative { "-" } else { "" });
    s.extend(digits.iter().rev().map(|d| char::from(b'0' + d)));
    s
}

pub struct Evaluation {
    pub status: String,
    pub kind: &'static str,
    pub value: String,
    pub cycles: u64,
    pub steps: u32,
    pub peak_heap: u16,
    pub peak_stack: u16,
}

pub fn result(p: &[u8]) -> Result<Evaluation> {
    if p.len() < 28 || p.len() != 28 + usize::from(word(p, 2)) {
        return Err("invalid RSP_RESULT length".into());
    }
    let n = i64::from_le_bytes(p[4..12].try_into()?);
    let bytes = &p[28..];
    let status = match p[0] {
        0 => "OK".into(),
        1 => "ERR_EVAL".into(),
        2 => "ERR_TYPE".into(),
        3 => "ERR_DIV_ZERO".into(),
        4 => "ERR_OOM".into(),
        5 => "ERR_BAD_PROG".into(),
        6 => format!("UNSUPPORTED_BUILTIN({n})"),
        7 => "ERR_BAD_ARGS".into(),
        _ => return Err("unknown result status".into()),
    };
    let (kind, value) = match (p[0], p[1], bytes.len()) {
        (0, 1, 0) => ("INT64", n.to_string()),
        (0, 2, 0) if matches!(n, 0 | 1) => ("BOOL", (n == 1).to_string()),
        (0, 3, 0) => ("UNIT", "()".into()),
        (0, 4, 0..=256) => (
            "BYTESTRING",
            format!(
                "0x{}",
                bytes.iter().map(|b| format!("{b:02x}")).collect::<String>()
            ),
        ),
        (0, 5, 0) => ("CONSTR", n.to_string()),
        (0, 6, 0) => ("OPAQUE", "<opaque>".into()),
        (0, 7, 1..=64) => ("BIGINT", decimal(bytes)),
        (1..=7, 0, 0) => ("NONE", String::new()),
        _ => return Err("invalid result type or value".into()),
    };
    Ok(Evaluation {
        status,
        kind,
        value,
        cycles: u64::from_le_bytes(p[12..20].try_into()?),
        steps: u32::from_le_bytes(p[20..24].try_into()?),
        peak_heap: word(p, 24),
        peak_stack: word(p, 26),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ccitt_false() {
        assert_eq!(crc16(b"123456789"), 0x29b1);
    }

    #[test]
    fn frames() {
        let payload = [0x55; 512];
        let mut bytes = frame(0x81, &payload).unwrap();
        assert_eq!(&bytes[..5], b"UP\x81\0\x02");
        assert_eq!(response(&mut &bytes[..], PING, &payload).unwrap(), payload);
        bytes[9] ^= 1;
        assert!(response(&mut &bytes[..], PING, &payload).is_err());
        assert!(response(&mut &b"UP\x80\x01\x02"[..], RESET, &[]).is_err());
        assert!(frame(LOAD, &[0; 513]).is_err());
        let err = frame(0xff, &[4]).unwrap();
        assert_eq!(
            response(&mut &err[..], LOAD, &[0, 0])
                .unwrap_err()
                .to_string(),
            "ERR_BUSY"
        );
        let ok = frame(0x80, &[2, 0, 7, 0]).unwrap();
        let chunk = [2, 0, 3, 224, 1, 2, 3, 4, 5, 6, 7];
        assert_eq!(
            response(&mut &ok[..], STREAM, &chunk).unwrap(),
            [2, 0, 7, 0]
        );
        assert!(response(&mut &ok[..], LOAD, &chunk).is_err());
        assert!(frame(STREAM, &[0, 0, 4, 224]).is_err());
    }

    #[test]
    fn stream_frames() {
        let exec = args(&["int:228,bs:aa".into()]).unwrap();
        for size in [0, 1, 508, 509, 1016, 1017, 508 * 256 + 1] {
            let data: Vec<_> = (0..size).map(|i| i as u8).collect();
            let chunks: Vec<_> = stream_chunks(&exec, &data).unwrap().collect();
            assert_eq!(chunks.len(), (size.max(1) + 507) / 508);
            for (seq, payload) in chunks.iter().enumerate() {
                let wire = frame(STREAM, payload).unwrap();
                assert_eq!(&wire[..3], b"UP\x06");
                assert_eq!(word(&wire, 3) as usize, payload.len());
                assert_eq!(word(&wire, 5) as usize, seq);
                assert_eq!(
                    wire[7],
                    u8::from(seq == 0) | (u8::from(seq + 1 == chunks.len()) << 1)
                );
                assert_eq!(wire[8], 228);
                assert_eq!(
                    &wire[9..wire.len() - 2],
                    &data[seq * 508..size.min((seq + 1) * 508)]
                );
            }
        }
        for invalid in ["int:256", "int:-1", "bool:true"] {
            assert!(stream_chunks(&args(&[invalid.into()]).unwrap(), &[]).is_err());
        }
    }

    #[test]
    fn typed_arguments() {
        assert!(args(&[]).unwrap().is_empty());
        let data = args(&[
            "int:-2,bs:cAF0 bool:true".into(),
            "unit".into(),
            "bool:false".into(),
        ])
        .unwrap();
        assert_eq!(
            data,
            [0, 5, 1, 254, 255, 255, 255, 255, 255, 255, 255, 4, 2, 0, 0xca, 0xf0, 2, 1, 3, 2, 0]
        );
        for bad in [
            "int:9223372036854775808",
            "bool:0",
            "bs:0",
            "bs:xy",
            "unknown",
            "unit,,unit",
        ] {
            assert!(args(&[bad.into()]).is_err());
        }
        assert!(args(&vec!["unit".into(); 17]).is_err());
        assert_eq!(
            args(&[format!("bs:{}", "aa".repeat(507))]).unwrap().len(),
            512
        );
        assert!(args(&[format!("bs:{}", "aa".repeat(508))]).is_err());
    }

    #[test]
    fn decode_info() {
        let mut p = [0; 32];
        p[..16].copy_from_slice(b"CEK-BX\0\0UPLC110 ");
        p[16..26].copy_from_slice(&[1, 48, 13, 0, 0x34, 0x12, 0x10, 0x12, 0xff, 1]);
        let i = info(&p).unwrap();
        assert_eq!(i.design_id, "CEK-BX");
        assert_eq!(i.build_tag, "UPLC110");
        assert_eq!(
            (i.clk_mhz, i.bram_kb, i.lut_est, i.max_prog_bytes, i.caps),
            (48, 13, 0x1234, 4624, 511)
        );
        p[17] = 0;
        assert!(info(&p).is_err());
    }

    #[test]
    fn decode_result() {
        let mut p = vec![0; 28];
        p[12..20].copy_from_slice(&0x123456789abcdef0u64.to_le_bytes());
        p[20..].copy_from_slice(&[7, 0, 1, 0, 8, 1, 9, 2]);
        for (tag, n, expected) in [
            (1, -42i64, "-42"),
            (2, 1, "true"),
            (3, 0, "()"),
            (5, 17, "17"),
        ] {
            p[1] = tag;
            p[4..12].copy_from_slice(&n.to_le_bytes());
            let r = result(&p).unwrap();
            assert_eq!(r.value, expected);
            assert_eq!(
                (r.cycles, r.steps, r.peak_heap, r.peak_stack),
                (0x123456789abcdef0, 65543, 264, 521)
            );
        }
        p[0] = 6;
        p[1] = 0;
        p[4] = 21;
        assert_eq!(result(&p).unwrap().status, "UNSUPPORTED_BUILTIN(21)");
        p[..3].copy_from_slice(&[0, 4, 2]);
        assert!(result(&p).is_err());
        p.extend([0x9c, 0xff]);
        assert_eq!(result(&p).unwrap().value, "0x9cff");
        p[1] = 7;
        assert_eq!(result(&p).unwrap().value, "-100");
        p[2] = 65;
        p.resize(93, 0);
        assert!(result(&p).is_err());
    }
}
