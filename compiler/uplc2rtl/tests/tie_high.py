"""Reserve a dedicated LUT for constant one before nextpnr packs carries.

nextpnr 0.8 can merge $PACKER_VCC into the unused LUT of an SB_CARRY
whose I2 is driven by that very net. IceTime then sees a combinational
loop through the unused input and adds 1,000,000 ns. Use a real separate
cell, preserving every load and timing the actual routed bitstream.
"""
import json
import sys

with open(sys.argv[1]) as src:
    design = json.load(src)
probe = design["modules"]["probe"]
cells = probe["cells"]
wire = 1 + max(b for c in cells.values() for bits in c["connections"].values()
               for b in bits if isinstance(b, int))
for cell in cells.values():
    for port, bits in cell["connections"].items():
        if bits == ["1"]:
            cell["connections"][port] = [wire]
# Occupy the don't-care pins so indirect carry packing cannot merge it.
inputs = {f"I{i}": [bit] for i, bit in enumerate(probe["ports"]["arg_wr_data"]["bits"][:4])}
cells["constant_high"] = {
    "type": "ICESTORM_LC", "parameters": {"LUT_INIT": "1" * 16},
    "port_directions": {"O": "output", **dict.fromkeys(inputs, "input")}, "connections": {"O": [wire], **inputs},
    "attributes": {}, "hide_name": 0,
}
probe["netnames"]["constant_high_net"] = {"bits": [wire], "attributes": {}, "hide_name": 0}
with open(sys.argv[2], "w") as dst:
    json.dump(design, dst)
