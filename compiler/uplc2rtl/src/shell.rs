use crate::{
    lower::{Circuit, Ty},
    Options,
};
use std::fmt::Write;

// (engine direction, bit width, port name). Shared by module and shell bindings.
const PORTS: &[(bool, usize, &str)] = &[
    (true, 1, "clk"),
    (true, 1, "rst"),
    (true, 1, "eng_reset"),
    (true, 1, "load_wr_en"),
    (true, 16, "load_wr_addr"),
    (true, 8, "load_wr_data"),
    (false, 1, "load_overflow"),
    (true, 1, "arg_wr_en"),
    (true, 10, "arg_wr_addr"),
    (true, 8, "arg_wr_data"),
    (true, 1, "exec_start"),
    (true, 10, "exec_arg_len"),
    (false, 1, "exec_busy"),
    (false, 1, "exec_done"),
    (false, 8, "res_status"),
    (false, 8, "res_val_type"),
    (false, 64, "res_val_i64"),
    (false, 16, "res_val_len"),
    (false, 32, "res_steps"),
    (false, 16, "res_peak_heap"),
    (false, 16, "res_peak_stack"),
    (true, 9, "res_rd_addr"),
    (false, 8, "res_rd_data"),
];
fn range(w: usize) -> String {
    if w == 1 {
        String::new()
    } else {
        format!("[{}:0] ", w - 1)
    }
}
pub fn header(name: &str, xip: bool) -> String {
    let ports = PORTS
        .iter()
        .map(|&(input, w, n)| {
            format!(
                "    {} {}{n}",
                if input { "input wire" } else { "output wire" },
                range(w)
            )
        })
        .collect::<Vec<_>>()
        .join(",\n");
    let spi = if xip {
        ",\n    output wire SPI_SS, SPI_SCK, SPI_IO0, input wire SPI_IO1"
    } else {
        ""
    };
    format!("module {name}_core (\n{ports}{spi}\n);\n")
}
pub fn top(o: &Options, xip: bool, caps: u32) -> String {
    let name = &o.name;
    let clk = o.clock_mhz;
    let fast = u8::from(clk == 48);
    let tag = format!("{:8.8}", name.to_ascii_uppercase());
    let spi = if xip {
        ", output wire SPI_SS, SPI_SCK, SPI_IO0, input wire SPI_IO1"
    } else {
        ""
    };
    let mut s=format!("module {name}_bx_top(input wire CLK, output wire LED, inout wire USB_P, USB_N, output wire USB_PU{spi});\n");
    let mut pins = vec![];
    for &(_, w, n) in PORTS {
        writeln!(s, "wire {}{n};", range(w)).unwrap();
        pins.push(format!(".{n}({n})"))
    }
    let engine = pins.join(",\n    ");
    let shell = engine.replace(".clk(clk)", ".clk_core(clk)");
    let flash = if xip {
        ",\n    .SPI_SS(SPI_SS), .SPI_SCK(SPI_SCK), .SPI_IO0(SPI_IO0), .SPI_IO1(SPI_IO1)"
    } else {
        ""
    };
    writeln!(
        s,
        r#"bx_shell #(
    .DESIGN_ID({{"RTL-BX",16'b0}}), .BUILD_TAG("{tag}"), .CLK_MHZ({clk}), .CORE_CLK_48MHZ({fast}),
    .BRAM_KB(0), .MAX_PROG_BYTES(0), .CAPS(32'h{caps:08x})
) shell (
    .CLK(CLK), .LED(LED), .USB_P(USB_P), .USB_N(USB_N), .USB_PU(USB_PU),
    {shell},
    .stream_wr_en(), .stream_wr_data(), .stream_last(), .stream_flags(), .stream_builtin_id(),
    .stream_ready(1'b1)
);
{name}_core engine (
    {engine}{flash}
);
endmodule"#
    )
    .unwrap();
    s
}
pub fn caps(c: &Circuit, xip: bool) -> u32 {
    let mut bits = if c.params.is_empty() { 0 } else { 2 };
    if c.constr_case {
        bits |= 4
    }
    for i in 0..c.nodes.len() {
        match c.ty(i) {
            Ty::ByteString(_) => bits |= 8,
            Ty::BigInt => bits |= 64,
            _ => (),
        }
    }
    for &t in &c.used {
        bits |= match t {
            18 => 16,
            20 | 72 => 32,
            _ => 0,
        }
    }
    bits | if xip { 256 } else { 0 }
}
