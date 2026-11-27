// tt_pll -- one GW5AST-138 hard PLL with the 40-odd unused ports tied off.
// SPDX-License-Identifier: MIT
//
//   Fpfd   = FCLKIN / IDIV                 19 .. 81.25 MHz
//   FVCO   = Fpfd * FBDIV * MDIV           650 .. 1300 MHz (see SKILL.md for the
//                                          few measured points above the band)
//   CLKOUTn = FVCO / ODIVn                 up to 1000 MHz
//
// Outputs of one PLL are phase-related, so e.g. a pixel clock and its 5x
// serial clock should come from the same PLL. Pin the instance with
// INS_LOC "<path>.pll" PLL_R[n]; and give every output you use its own
// create_clock in the SDC: nextpnr does not derive PLL output frequencies.
//
// Example, the HDMI 720p60 chain (both points measured on hardware):
//   tt_pll #(.FCLKIN("50"), .MDIV(27), .ODIV0(50))        p27 (sys_clk, clk27, , , );
//   tt_pll #(.FCLKIN("27"), .MDIV(55), .ODIV0(20), .ODIV1(4), .EN1("TRUE"))
//          phdmi (clk27, pix_clk /*74.25*/, pix_clk5 /*371.25*/, , lock);
`default_nettype none
module tt_pll #(
    parameter FCLKIN = "50",                // input frequency in MHz, a string
    parameter integer IDIV  = 1,
    parameter integer FBDIV = 1,
    parameter integer MDIV  = 16,
    parameter integer ODIV0 = 8,
    parameter integer ODIV1 = 8,
    parameter integer ODIV2 = 8,
    parameter EN1 = "FALSE",                // "TRUE" to enable CLKOUT1
    parameter EN2 = "FALSE"                 // "TRUE" to enable CLKOUT2
) (
    input  wire clkin,
    output wire clkout0,
    output wire clkout1,
    output wire clkout2,
    output wire lock
);
    PLL #(
        .FCLKIN(FCLKIN), .IDIV_SEL(IDIV), .FBDIV_SEL(FBDIV), .MDIV_SEL(MDIV),
        .ODIV0_SEL(ODIV0), .ODIV1_SEL(ODIV1), .ODIV2_SEL(ODIV2),
        .CLKOUT0_EN("TRUE"), .CLKOUT1_EN(EN1), .CLKOUT2_EN(EN2)
    ) pll (
        .CLKIN(clkin), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0),
        .RESET_I(1'b0), .RESET_O(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .MDSEL(7'b0), .MDSEL_FRAC(3'b0),
        .ODSEL0(7'b0), .ODSEL0_FRAC(3'b0), .ODSEL1(7'b0), .ODSEL2(7'b0),
        .ODSEL3(7'b0), .ODSEL4(7'b0), .ODSEL5(7'b0), .ODSEL6(7'b0),
        .DT0(4'b0), .DT1(4'b0), .DT2(4'b0), .DT3(4'b0),
        .ICPSEL(6'b0), .LPFRES(3'b0), .LPFCAP(2'b0),
        .PSSEL(3'b0), .PSDIR(1'b0), .PSPULSE(1'b0),
        .ENCLK0(1'b1), .ENCLK1(EN1 == "TRUE"), .ENCLK2(EN2 == "TRUE"),
        .ENCLK3(1'b0), .ENCLK4(1'b0), .ENCLK5(1'b0), .ENCLK6(1'b0),
        .SSCPOL(1'b0), .SSCON(1'b0), .SSCMDSEL(7'b0), .SSCMDSEL_FRAC(3'b0),
        .LOCK(lock), .CLKOUT0(clkout0), .CLKOUT1(clkout1), .CLKOUT2(clkout2));
endmodule
`default_nettype wire
