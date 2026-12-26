//! Resource sharing. Dispatch remains stable until the selected operation
//! completes, so operands are live for the entire device transaction.
use crate::{lower::*, Result};
use std::{
    collections::{BTreeMap, BTreeSet},
    fmt::Write,
};

struct Call<'a> {
    id: Id,
    slot: usize,
    tag: u8,
    args: &'a [Id],
}
fn select(calls: &[Call], value: impl Fn(&Call) -> String) -> String {
    let mut s = String::new();
    for (i, c) in calls.iter().enumerate() {
        if i + 1 < calls.len() {
            write!(s, "dispatch == {} ? {} : ", c.slot, value(c)).unwrap()
        } else {
            s.push_str(&value(c))
        }
    }
    s
}
pub fn emit(c: &Circuit, s: &mut String, files: &mut BTreeSet<&'static str>) -> Result<String> {
    let mut modules = String::new();
    let mut groups: BTreeMap<&str, Vec<Call>> = BTreeMap::new();
    for (index, (_, act)) in c.effects.iter().enumerate() {
        let Action::Run(id) = *act else { continue };
        let Node::Op(tag, args) = &c.nodes[id] else {
            unreachable!()
        };
        let group = match tag {
            0..=9 if args.iter().any(|&i| c.ty(i) == &Ty::BigInt) => "big",
            2 => "multiply",
            3..=6 => "divider",
            18 => "sha",
            20 | 72 => "blake",
            t if mailbox_builtin(*t) => "xip",
            _ => return Err(crate::ast::unwired((*tag).into())),
        };
        groups.entry(group).or_default().push(Call {
            id,
            slot: index + 1,
            tag: *tag,
            args,
        })
    }
    for (g, calls) in groups {
        let run = calls
            .iter()
            .map(|v| format!("dispatch == {}", v.slot))
            .collect::<Vec<_>>()
            .join(" || ");
        writeln!(
            s,
            "\nwire {g}_run = busy && ({run});\nwire {g}_done;\nwire [7:0] {g}_error;"
        )
        .unwrap();
        match g {
            "multiply" | "divider" => {
                let a = select(&calls, |v| format!("v{}", v.args[0]));
                let b = select(&calls, |v| format!("v{}", v.args[1]));
                let op = if g == "divider" {
                    modules.push_str(include_str!("rtl/divider.v"));
                    format!(".op({}), ", select(&calls, |v| format!("4'd{}", v.tag)))
                } else {
                    modules.push_str(include_str!("rtl/multiply.v"));
                    String::new()
                };
                writeln!(s,"wire [63:0] {g}_answer;\n@NAME@_{g} arithmetic_{g} (.clk(clk), .reset(reset), .run({g}_run),\n    {op}.a({a}), .b({b}), .done({g}_done), .error({g}_error), .answer({g}_answer));").unwrap()
            }
            "sha" | "blake" => {
                let (name, path) = if g == "sha" {
                    ("sha256_core", "hw/crypto/sha256_core.v")
                } else {
                    ("blake2b_core", "hw/crypto/blake2b_core.v")
                };
                files.insert(path);
                let mode = if g == "blake" {
                    format!(
                        ".out_len_224({}), ",
                        select(&calls, |v| format!("1'b{}", u8::from(v.tag == 72)))
                    )
                } else {
                    String::new()
                };
                let len = select(&calls, |v| format!("len{}", v.args[0]));
                let byte = select(&calls, |v| format!("v{}[{g}_offset * 8 +: 8]", v.args[0]));
                writeln!(
                    s,
                    r#"reg {g}_active;
reg [15:0] {g}_index;
wire {g}_ready;
wire [15:0] {g}_len = {len};
wire [15:0] {g}_offset = {g}_len - 16'd1 - {g}_index;
wire {g}_valid = {g}_active && {g}_index < {g}_len;
wire [255:0] {g}_answer;
assign {g}_error = 0;
{name} hash_{g} (.clk(clk), .rst(reset), .start({g}_run && !{g}_active),
    {mode}.msg_len({g}_len), .din_valid({g}_valid), .din_byte({byte}),
    .din_ready({g}_ready), .done({g}_done), .digest({g}_answer));
always @(posedge clk) begin
    if (reset || {g}_done) begin
        {g}_active <= 0;
        {g}_index <= 0;
    end else if ({g}_run) begin
        {g}_active <= 1;
        if ({g}_valid && {g}_ready) {g}_index <= {g}_index + 1'b1;
    end
end"#
                )
                .unwrap()
            }
            "big" => {
                files.insert("hw/crypto/bigint_alu.v");
                let op = select(&calls, |v| {
                    format!("4'd{}", [0, 1, 2, 3, 5, 6, 4, 7, 8, 9][v.tag as usize])
                });
                let operand = |n: usize| {
                    select(&calls, |v| {
                        let i = v.args[n];
                        if c.ty(i) == &Ty::Int64 {
                            format!("{{{{448{{v{i}[63]}}}},v{i}}}")
                        } else {
                            format!("v{i}")
                        }
                    })
                };
                writeln!(
                    s,
                    "wire [3:0] big_op = {op};\nwire [511:0] big_a = {};\nwire [511:0] big_b = {};",
                    operand(0),
                    operand(1)
                )
                .unwrap();
                s.push_str(include_str!("rtl/bigint.v"))
            }
            "xip" => {
                files.extend([
                    "hw/xip/crypto_xip_coproc.v",
                    "hw/xip/rv32i_xip_cpu.v",
                    "hw/xip/spi_flash_xip.v",
                    "hw/crypto/keccak_core.v",
                    "hw/crypto/sha256_core.v",
                ]);
                mailbox(c, s, &calls)?;
            }
            _ => unreachable!(),
        }
        for call in &calls {
            let i = call.id;
            let bits = c.ty(i).bits();
            let answer = match (g, call.tag) {
                ("xip" | "big", _) if bits == 1 => format!("{g}_bool"),
                ("xip", _) => format!("xip_answer[{}:0]", bits - 1),
                ("blake", 72) => "blake_answer[255:32]".to_owned(),
                _ => format!("{g}_answer"),
            };
            writeln!(s,"wire complete{i} = {g}_done;\nwire [7:0] error{i} = {g}_error;\nwire [{}:0] answer{i} = {answer};",bits-1).unwrap();
            if let Ty::ByteString(n) = c.ty(i) {
                if g == "xip" {
                    writeln!(s, "wire [15:0] size{i} = {{6'd0,xip_length}};").unwrap()
                } else {
                    writeln!(s, "wire [15:0] size{i} = {n};").unwrap()
                }
            }
        }
    }
    Ok(modules)
}

// Every size and offset is bounded at specialization time. Hash input is
// unframed. Multi-operand calls include one u16le length per argument.
fn mailbox(c: &Circuit, s: &mut String, calls: &[Call]) -> Result<()> {
    let mut bits = 8;
    writeln!(s, "reg [9:0] xip_addr;").unwrap();
    for call in calls {
        let id = call.id;
        bits = bits.max(c.ty(id).bits());
        let raw = matches!(call.tag, 19 | 71 | 86);
        let mut max = 0;
        let mut offset = "10'd0".to_owned();
        let mut data = String::new();
        for (n, &arg) in call.args.iter().enumerate() {
            let field = format!("x{id}_{n}");
            let (len, width) = match c.ty(arg) {
                Ty::ByteString(cap) => (format!("len{arg}[9:0]"), *cap),
                Ty::Int64 => {
                    writeln!(
                        s,
                        "wire [255:0] {field}_scalar = {{{{192{{v{arg}[63]}}}},v{arg}}};"
                    )
                    .unwrap();
                    ("10'd32".to_owned(), 32)
                }
                _ => return Err(crate::unsupported("XIP operand type")),
            };
            if !raw {
                write!(data,"xip_addr == {offset} ? {field}_len[7:0] : xip_addr == ({offset} + 10'd1) ? {{6'd0,{field}_len[9:8]}} : ").unwrap();
                offset = format!("({offset} + 10'd2)");
                max += 2
            }
            max += width;
            let end = format!("{field}_end");
            writeln!(
                s,
                "wire [9:0] {field}_len = {len};\nwire [9:0] {end} = {offset} + {field}_len;"
            )
            .unwrap();
            let byte = if c.ty(arg) == &Ty::Int64 {
                format!("{field}_scalar[(xip_addr - {offset})*8 +: 8]")
            } else {
                format!("v{arg}[({end} - 1 - xip_addr)*8 +: 8]")
            };
            write!(data, "xip_addr < {end} ? {byte} : ").unwrap();
            offset = end
        }
        if max > 1023 {
            return Err(crate::unsupported("XIP mailbox capacity"));
        }
        writeln!(
            s,
            "wire [7:0] x{id}_data = {data}8'd0;\nwire [9:0] x{id}_size = {offset};"
        )
        .unwrap()
    }
    let id = select(calls, |v| format!("8'd{}", v.tag));
    let write = select(calls, |v| format!("x{}_data", v.id));
    let count = select(calls, |v| format!("x{}_size", v.id));
    let expected = select(calls, |v| format!("10'd{}", c.ty(v.id).bits() / 8));
    writeln!(s,"wire [7:0] xip_id = {id};\nwire [7:0] xip_write = {write};\nwire [9:0] xip_count = {count};\nwire [9:0] xip_expected = {expected};\nlocalparam XIP_BITS = {bits};\nreg [XIP_BITS-1:0] xip_answer;").unwrap();
    s.push_str(include_str!("rtl/xip.v"));
    Ok(())
}
