# The fast BX top aliases the core clock to the USB PLL. After packing
# there is a single 48 MHz domain, even when its surviving net is "clk".
for net in ("clk_core", "clk", "shell.clk_usb"):
    if net in ctx.nets:
        ctx.addClock(net, 48)
