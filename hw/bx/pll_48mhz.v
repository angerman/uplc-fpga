// TinyFPGA BX 16 MHz -> 48 MHz PLL (verified via `icepll -i 16 -o 48`)
//
// Given input frequency:      16.000 MHz (pin B2 MEMS oscillator)
// Requested output frequency: 48.000 MHz (USB Full-Speed 4x oversampling)
// Achieved output frequency:  48.000 MHz (exact)
// F_PFD = 16.000 MHz, F_VCO = 768.000 MHz
// DIVR = 0, DIVF = 47, DIVQ = 4, FILTER_RANGE = 1

module pll_48mhz (
    input  wire clk_in_16mhz,
    output wire clk_out_48mhz,
    output wire locked
);
`ifdef VERILATOR
    assign clk_out_48mhz = clk_in_16mhz;
    assign locked        = 1'b1;
`else
    SB_PLL40_CORE #(
        .FEEDBACK_PATH("SIMPLE"),
        .DIVR(4'b0000),         // DIVR = 0
        .DIVF(7'b0101111),      // DIVF = 47
        .DIVQ(3'b100),          // DIVQ = 4
        .FILTER_RANGE(3'b001)   // FILTER_RANGE = 1
    ) u_pll (
        .LOCK(locked),
        .RESETB(1'b1),
        .BYPASS(1'b0),
        .REFERENCECLK(clk_in_16mhz),
        .PLLOUTGLOBAL(clk_out_48mhz)
    );
`endif
endmodule
