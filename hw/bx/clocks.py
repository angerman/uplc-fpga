# SPDX-License-Identifier: Apache-2.0
# Shared nextpnr-ice40 pre-pack clock constraints for TinyFPGA BX tops.
for net in ("clk_core", "clk"):
    if net in ctx.nets:
        ctx.addClock(net, 16)
if "shell.clk_usb" in ctx.nets:
    ctx.addClock("shell.clk_usb", 48)
