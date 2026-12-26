"""nextpnr-ice40 pre-place hook for the 0.8 constant/carry packing issue.

When the packer uses the unused LUT alongside a carry as VCC, that carry
can itself consume VCC on I2. icetime sees a combinational self-loop.
Give this constant its own physical logic cell before placing and routing.
Keep every carry input and output, and run timing on the resulting ASC.
"""
for name, value in (("$PACKER_VCC_NET", "1"), ("$PACKER_GND_NET", "0")):
    if name not in ctx.nets:
        continue
    cell = ctx.nets[name].driver.cell
    if cell is None or cell.type != "ICESTORM_LC":
        continue
    if not any(port.net is not None and port.net.name == name
               for key, port in cell.ports if key in ("I0", "I1", "I2", "I3")):
        continue
    assert ctx.nets[name].driver.port == "O"
    assert cell.params["DFF_ENABLE"] == "0"
    assert cell.params["CARRY_ENABLE"] == "1"
    source = "dedicated_" + name[1:]
    ctx.createCell(source, "ICESTORM_LC")
    lut = ctx.cells[source]
    lut.addOutput("O")
    lut.setParam("LUT_INIT", value * 16)
    ctx.disconnectPort(cell.name, "O")
    ctx.connectPort(name, source, "O")
    print("Placed constant on separate LUT", name)
