use crate::{devices, lower::*, shell, Options, Output, Result};
use std::collections::BTreeSet;
use std::fmt::Write;

pub fn emit(c: Circuit, o: &Options) -> Result<Output> {
    let mut files = BTreeSet::new();
    let xip = c.used.iter().copied().any(mailbox_builtin);
    let mut s = shell::header(&o.name, xip);
    s.push_str(
        r#"
wire reset = rst | eng_reset;
reg busy, done;
wire [15:0] dispatch;
reg [7:0] status, value_type;
reg [63:0] value;
reg [31:0] steps;
reg [15:0] value_len;
assign load_overflow = load_wr_en;
assign exec_busy = busy;
assign exec_done = done;
assign res_status = status;
assign res_val_type = value_type;
assign res_val_i64 = value;
assign res_val_len = value_len;
assign res_steps = steps;
assign res_peak_heap = 0;
assign res_peak_stack = 0;
"#,
    );
    inputs(&mut s, &c);
    let registered = signals(&mut s, &c);
    let units = devices::emit(&c, &mut s, &mut files)?;
    control(&mut s, &c, registered);
    s.push_str("endmodule\n");
    s.push_str(&units);
    let caps = shell::caps(&c, xip);
    let top = shell::top(o, xip, caps);
    let params: Vec<_> = c.params.iter().map(|&i| c.ty(i).clone()).collect();
    let result = c.result.map(|i| c.ty(i).clone());
    let ret = result.as_ref().map_or("None".into(), |t| format!("{t:?}"));
    let args = params
        .iter()
        .map(|t| format!("\"{t:?}\""))
        .collect::<Vec<_>>()
        .join(", ");
    let files: Vec<_> = files.into_iter().collect();
    let used = c.used.iter().copied().collect::<Vec<_>>();
    let manifest = format!(
        r#"{{
  "module": "{0}_core",
  "top": "{0}_bx_top",
  "clock_mhz": {1},
  "caps": {caps},
  "parameters": [{args}],
  "return_type": "{ret}",
  "used_builtins": {used:?},
  "additional_files": {files:?}
}}
"#,
        o.name, o.clock_mhz
    );
    Ok(Output {
        core: s.replace("@NAME@", &o.name),
        top,
        manifest,
        params,
        result,
        used: c.used,
        files,
        name: o.name.clone(),
    })
}

// Sequential replay lets us decode the envelope directly into flip-flops.
// No RX buffer and no work proportional to message length after exec_start.
fn inputs(s: &mut String, c: &Circuit) {
    let count = c.params.len();
    for &i in &c.params {
        writeln!(s, "reg [{}:0] v{i};", c.ty(i).bits() - 1).unwrap();
        if matches!(c.ty(i), Ty::ByteString(_)) {
            writeln!(s, "reg [15:0] len{i};").unwrap()
        }
    }
    writeln!(
        s,
        r#"
reg [9:0] received;
reg malformed;
reg [6:0] field;
reg [8:0] left;
always @(posedge clk) begin
    if (reset || exec_start) begin
        received <= 0;
        malformed <= 0;
        field <= 0;
        left <= 0;
    end else if (arg_wr_en && !busy) begin
        received <= received + 1'b1;
        if (arg_wr_addr != received || received >= 512) malformed <= 1;
        case (field)
        0: begin
            if (arg_wr_data != 0) malformed <= 1;
            field <= 1;
        end
        1: begin
            if (arg_wr_data != {count}) malformed <= 1;
            field <= 2;
        end"#
    )
    .unwrap();
    let mut k = 2;
    for &i in &c.params {
        let ty = c.ty(i);
        let next = k + match ty {
            Ty::ByteString(_) => 4,
            Ty::Unit => 1,
            _ => 2,
        };
        writeln!(s,"        {k}: begin\n            if (arg_wr_data != {}) malformed <= 1;\n            field <= {};",ty.tag(),k+1).unwrap();
        match ty {
            Ty::Unit => writeln!(s, "            v{i} <= 0;").unwrap(),
            Ty::Int64 => writeln!(s, "            left <= 8;").unwrap(),
            Ty::ByteString(_) => writeln!(s, "            v{i} <= 0;").unwrap(),
            _ => (),
        }
        writeln!(s, "        end").unwrap();
        match ty{
        Ty::ByteString(n)=>{
            writeln!(s,r#"        {}: begin
            left <= {{1'b0,arg_wr_data}};
            field <= {};
        end
        {}: begin
            if ({{arg_wr_data,left[7:0]}} > 16'd{n}) begin
                malformed <= 1;
                len{i} <= 0;
            end else begin
                left[8] <= arg_wr_data[0];
                len{i} <= {{arg_wr_data,left[7:0]}};
            end
            field <= arg_wr_data == 0 && left == 0 ? {next} : {};
        end"#,k+1,k+2,k+2,k+3).unwrap()
        }
        Ty::Bool=>writeln!(s,"        {}: begin\n            if (arg_wr_data > 1) malformed <= 1;\n            v{i} <= arg_wr_data[0];\n            field <= {next};\n        end",k+1).unwrap(),
        _=>()
    }
        if matches!(ty, Ty::Int64 | Ty::ByteString(_)) {
            let shift = if *ty == Ty::Int64 {
                format!("{{arg_wr_data, v{i}[63:8]}}")
            } else if ty.bits() == 8 {
                "arg_wr_data".into()
            } else {
                format!("{{v{i}[{}:0], arg_wr_data}}", ty.bits() - 9)
            };
            writeln!(s,"        {}: begin\n            v{i} <= {shift};\n            left <= left - 1'b1;\n            if (left == 1) field <= {next};\n        end",next-1).unwrap()
        }
        writeln!(s, "        // End of argument {i}").unwrap();
        k = next
    }
    let empty = if count == 0 { " || received == 0" } else { "" };
    writeln!(
        s,
        r#"        default: malformed <= 1;
        endcase
    end
end
wire args_ok = !malformed && exec_arg_len == received && (field == {k}{empty});"#
    )
    .unwrap()
}

// Compare the later argument during replay. Little endian means each
// new differing byte supersedes every previous one. Bias only the sign
// byte. Equal bytes propagate the low-order comparison (seed < or <=).
fn replay_compare(s: &mut String, c: &Circuit, id: Id, a: Id, b: Id, inclusive: bool) {
    let earlier = a.min(b);
    let mut field = 3;
    for &p in c.params.iter().take(a.max(b)) {
        field += match c.ty(p) {
            Ty::ByteString(_) => 4,
            Ty::Unit => 1,
            _ => 2,
        }
    }
    let (lhs, rhs) = if a < b {
        ("old", "new")
    } else {
        ("new", "old")
    };
    let seed = u8::from(inclusive);
    writeln!(
        s,
        r#"reg v{id};
wire [2:0] idx{id} = -left[2:0];
wire [7:0] bias{id} = left == 1 ? 8'h80 : 8'h00;
wire [7:0] old{id} = v{earlier}[idx{id}*8 +: 8] ^ bias{id};
wire [7:0] new{id} = arg_wr_data ^ bias{id};
always @(posedge clk)
    if (arg_wr_en && !busy && field == {field})
        v{id} <= old{id} == new{id} ? (left == 8 ? 1'b{seed} : v{id}) : {lhs}{id} < {rhs}{id};"#
    )
    .unwrap()
}

fn padded(c: &Circuit, src: Id, width: usize) -> String {
    let padding = width - c.ty(src).bits();
    if padding == 0 {
        format!("v{src}")
    } else {
        format!("{{{padding}'d0,v{src}}}")
    }
}

fn signals(s: &mut String, c: &Circuit) -> bool {
    let mut registered = false;
    for (i, node) in c.nodes.iter().enumerate() {
        let t = c.ty(i);
        let bits = t.bits();
        let bytes = matches!(t, Ty::ByteString(_));
        let mut size = None;
        let expr = match node {
            Node::Param => continue,
            Node::Reg => {
                writeln!(s, "reg [{}:0] v{i};", bits - 1).unwrap();
                if bytes {
                    writeln!(s, "reg [15:0] len{i};").unwrap()
                }
                continue;
            }
            Node::Literal(data) => {
                let mut data = data.clone();
                if bytes {
                    size = Some(data.len().to_string())
                } else {
                    data.reverse()
                }
                if bits == 1 {
                    format!("1'b{}", data[0])
                } else if data.is_empty() {
                    "0".into()
                } else {
                    let hex: String = data.iter().map(|b| format!("{b:02x}")).collect();
                    format!("{bits}'h{hex}")
                }
            }
            Node::Mux(k, a, b) => {
                if bytes {
                    size = Some(format!("v{k} ? len{a} : len{b}"))
                }
                format!("v{k} ? {} : {}", padded(c, *a, bits), padded(c, *b, bits))
            }
            Node::Op(tag, args) => {
                if c.effects
                    .iter()
                    .any(|(_, a)| matches!(a,Action::Run(id) if *id==i))
                {
                    writeln!(s, "reg [{}:0] v{i};\nreg valid{i};", bits - 1).unwrap();
                    if bytes {
                        writeln!(s, "reg [15:0] len{i};").unwrap()
                    }
                    continue;
                }
                let a = args[0];
                if *tag == 13 {
                    format!("{{48'd0,len{a}}}")
                } else {
                    let b = args[1];
                    match tag {
                        0 | 1 => {
                            let op = if *tag == 0 { "+" } else { "-" };
                            writeln!(
                                s,
                                "wire [64:0] ext{i} = {{v{a}[63],v{a}}} {op} {{v{b}[63],v{b}}};"
                            )
                            .unwrap();
                            format!("ext{i}[63:0]")
                        }
                        7 => format!("v{a} == v{b}"),
                        8 | 9
                            if a != b
                                && matches!(c.nodes[a], Node::Param)
                                && matches!(c.nodes[b], Node::Param) =>
                        {
                            replay_compare(s, c, i, a, b, *tag == 9);
                            continue;
                        }
                        8 | 9 => format!(
                            "$signed(v{a}) {} $signed(v{b})",
                            if *tag == 8 { "<" } else { "<=" }
                        ),
                        // A pair of bits from each operand fills a LUT4.
                        // Register the partial matches before reduction. Both
                        // inputs are stable from the start edge to completion.
                        15 if matches!(c.nodes[a], Node::Param)
                            && matches!(c.nodes[b], Node::Param)
                            && c.ty(a) == c.ty(b) =>
                        {
                            registered = true;
                            let pairs = c.ty(a).bits() / 2;
                            writeln!(
                                s,
                                r#"reg [{}:0] equal{i};
integer j{i};
always @(posedge clk) begin
    for (j{i}=0; j{i}<{pairs}; j{i}=j{i}+1)
        equal{i}[j{i}] <= v{a}[j{i}*2 +: 2] == v{b}[j{i}*2 +: 2];
end"#,
                                pairs - 1
                            )
                            .unwrap();
                            format!("len{a} == len{b} && &equal{i}")
                        }
                        15 => {
                            let width = c.ty(a).bits().max(c.ty(b).bits());
                            format!(
                                "len{a} == len{b} && {} == {}",
                                padded(c, a, width),
                                padded(c, b, width)
                            )
                        }
                        _ => unreachable!(),
                    }
                }
            }
        };
        writeln!(s, "wire [{}:0] v{i} = {expr};", bits - 1).unwrap();
        if let Some(n) = size {
            writeln!(s, "wire [15:0] len{i} = {n};").unwrap()
        }
    }
    registered
}

fn update(s: &mut String, c: &Circuit, reg: Id, src: Id) {
    writeln!(
        s,
        "            v{reg} <= {};",
        padded(c, src, c.ty(reg).bits())
    )
    .unwrap();
    if matches!(c.ty(reg), Ty::ByteString(_)) {
        writeln!(s, "            len{reg} <= len{src};").unwrap()
    }
}

fn control(s: &mut String, c: &Circuit, registered: bool) {
    // A single pure backedge can check sign extension in parallel with
    // the next iteration. The saved sign pair is valid only after a jump.
    // This keeps the carry output off the global register-enable network.
    let fast = c.effects.split_last().is_some_and(|((path, last), prior)| {
        matches!(last, Action::Recur(_))
            && prior
                .iter()
                .all(|(p, a)| p == path && matches!(a, Action::CheckOverflow(_)))
    });
    if fast {
        writeln!(
            s,
            "reg advanced;\nalways @(posedge clk) advanced <= busy && !reset && !exec_start;"
        )
        .unwrap();
        for (_, act) in &c.effects {
            if let Action::CheckOverflow(i) = act {
                writeln!(
                    s,
                    "reg [1:0] sign{i};\nalways @(posedge clk) sign{i} <= ext{i}[64:63];"
                )
                .unwrap();
            }
        }
    }
    let mut clear = String::new();
    let mut serial = false;
    writeln!(
        s,
        "\n// First live effect wins. Zero means return.\nassign dispatch ="
    )
    .unwrap();
    for (index, (path, act)) in c.effects.iter().enumerate() {
        let mut terms = path
            .iter()
            .map(|(i, b)| format!("{}v{i}", if *b { "" } else { "!" }))
            .collect::<Vec<_>>();
        match act {
            Action::CheckOverflow(i) if fast => terms = vec![format!("advanced && (^sign{i})")],
            Action::CheckOverflow(i) => terms.push(format!("(ext{i}[64] != ext{i}[63])")),
            Action::Run(i) => {
                serial = true;
                terms.push(format!("!valid{i}"));
                writeln!(clear, "        valid{i} <= 0;").unwrap()
            }
            _ => (),
        }
        let guard = if terms.is_empty() {
            "1'b1".into()
        } else {
            terms.join(" && ")
        };
        writeln!(s, "    ({guard}) ? 16'd{} :", index + 1).unwrap()
    }
    writeln!(s, "    16'd0;").unwrap();
    let mut capture = String::new();
    let mut tag = 0;
    let mut val = "64'd0".to_owned();
    let mut len = "16'd0".to_owned();
    if let Some(i) = c.result {
        let t = c.ty(i);
        tag = t.tag();
        match t {
            Ty::Int64 | Ty::Constr(..) => val = format!("v{i}"),
            Ty::Bool => val = format!("{{63'd0,v{i}}}"),
            Ty::ByteString(_) | Ty::BigInt => {
                let big = *t == Ty::BigInt;
                len = if big {
                    "16'd64".into()
                } else {
                    format!("len{i}")
                };
                let bits = t.bits();
                let idx = if big {
                    "{7'd0,res_rd_addr}"
                } else {
                    "value_len - 16'd1 - {7'd0,res_rd_addr}"
                };
                writeln!(s,"reg [{}:0] result_bytes;\nreg [7:0] read_byte;\nwire [15:0] read_index = {idx};\nalways @(posedge clk) read_byte <= result_bytes[read_index * 8 +: 8];\nassign res_rd_data = read_byte;",bits-1).unwrap();
                capture = format!("result_bytes <= v{i};")
            }
            Ty::Unit => (),
        }
    }
    if capture.is_empty() {
        writeln!(s, "assign res_rd_data = 0;").unwrap()
    }
    let staged = registered || serial || !c.regs.is_empty();
    let execute = if staged {
        "busy"
    } else {
        "exec_start && args_ok"
    };
    writeln!(
        s,
        r#"
task finish;
    input [7:0] code;
    input [7:0] kind;
    input [63:0] data;
    input [15:0] size;
    begin
        busy <= 0;
        done <= 1;
        status <= code;
        value_type <= kind;
        value <= data;
        value_len <= size;
    end
endtask
always @(posedge clk) begin
    done <= 0;
    if (reset) begin
        busy <= 0;
        steps <= 0;
        status <= 0;
        value_type <= 0;
        value <= 0;
        value_len <= 0;
{clear}    end else if (exec_start && !args_ok) begin
        steps <= 0;
        finish(7,0,0,0);
"#
    )
    .unwrap();
    if staged {
        writeln!(
            s,
            "    end else if (exec_start) begin\n        busy <= 1;\n        steps <= 0;\n{clear}"
        )
        .unwrap();
        for &(r, i) in &c.regs {
            update(s, c, r, i)
        }
    }
    writeln!(s,"    end else if ({execute}) begin\n        steps <= {};\n        case (dispatch)\n        0: begin\n            finish(0,{tag},{val},{len}); {capture}\n        end",if staged{"steps + 1'b1"}else{"1"}).unwrap();
    for (index, (_, act)) in c.effects.iter().enumerate() {
        writeln!(s, "        {}: begin", index + 1).unwrap();
        match act {
            Action::CheckOverflow(_) | Action::Fail => {
                writeln!(s, "            finish(1,0,0,0);").unwrap()
            }
            Action::Recur(ids) => {
                s.push_str(&clear);
                for (&(r, _), &i) in c.regs.iter().zip(ids) {
                    update(s, c, r, i)
                }
            }
            Action::Run(i) => {
                let offending = match c.nodes[*i] {
                    Node::Op(t, _) => t,
                    _ => unreachable!(),
                };
                writeln!(
                    s,
                    r#"            if (complete{i}) begin
                if (error{i} != 0) finish(error{i},0,error{i} == 6 ? 64'd{offending} : 64'd0,0);
                else begin
                    valid{i} <= 1;
                    v{i} <= answer{i};"#
                )
                .unwrap();
                if matches!(c.ty(*i), Ty::ByteString(_)) {
                    writeln!(s, "                    len{i} <= size{i};").unwrap()
                }
                writeln!(s, "                end\n            end").unwrap()
            }
        }
        writeln!(s, "        end").unwrap()
    }
    s.push_str("        default: finish(1,0,0,0);\n        endcase\n    end\nend\n")
}
