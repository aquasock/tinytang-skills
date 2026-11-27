// link_demo_top -- smallest complete core around tinytang_link.
// SPDX-License-Identifier: MIT
//
// Shows the integration pattern every core needs:
//   * a power-on reset that counts up from 0 (do not rely on flop init values)
//   * the link on its own reset; the core's reset is por | loading
//   * ROM frames (0x07) written into a block RAM
//   * custom frame types through the generic rx_* / tx_* ports:
//     0x7e "echo"   -- the payload comes back as a 0x7e frame
//     0x7d "status" -- answered with 0x7d and one byte: the core's 8-bit sum
//                      of the bytes loaded by the last 0x06/0x07 load
//
// Build (synthesis gates only shown; drop --synth-only for a bitstream):
//   build.sh -t link_demo_top -c link_demo.cst -s link_demo.sdc -o out \
//            link_demo_top.v tinytang_link.v
// Talk to it over the one-wire FT2232 port:
//   tang_console.py query --direct /dev/ttyUSB1 aa000101   -> aa 00 02 01 7f
//   tang_console.py query --direct /dev/ttyUSB1 aa00047e414243  -> aa 00 04 7e 41 42 43
//   tang_console.py query --direct /dev/ttyUSB1 aa00017d        -> aa 00 02 7d <sum>
`default_nettype none
module link_demo_top (
    input  wire sys_clk,                    // 50 MHz
    input  wire uart_rx,
    output wire uart_tx
);
    // ---- power-on reset: 2^16 clocks (1.3 ms) after configuration
    // Flops power up at 0 on GW5A; the initializer only tells simulation.
    /* verilator lint_off PROCASSINIT */
    reg [16:0] por_cnt = 17'd0;
    /* verilator lint_on PROCASSINIT */
    wire       por = !por_cnt[16];
    always @(posedge sys_clk) if (por) por_cnt <= por_cnt + 1'b1;

    wire        loading, rom_we, rx_start, rx_valid, rx_end, tx_done;
    wire [7:0]  rom_data, rx_type, rx_data;
    wire [23:0] rom_addr;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [10:0] tx_idx;
    /* verilator lint_on UNUSEDSIGNAL */
    // Outputs this demo does not use. A real core wires overlay to its OSD and
    // joy1/joy2 to its controller ports.
    /* verilator lint_off UNUSEDSIGNAL */
    wire        overlay;
    wire [15:0] joy1, joy2;
    wire [10:0] rx_idx;
    /* verilator lint_on UNUSEDSIGNAL */
    reg         tx_req;
    reg  [7:0]  tx_type;
    reg  [10:0] tx_len;
    wire [7:0]  tx_byte;

    tinytang_link #(.CLK_HZ(50_000_000), .CORE_ID(8'h7f)) link (
        .clk(sys_clk), .rst(por),           // NOT loading: the link must stay alive
        .uart_rx(uart_rx), .uart_tx(uart_tx),
        .overlay(overlay), .loading(loading),
        .rom_we(rom_we), .rom_data(rom_data), .rom_addr(rom_addr),
        .joy1(joy1), .joy2(joy2),
        .rx_start(rx_start), .rx_type(rx_type), .rx_valid(rx_valid),
        .rx_data(rx_data), .rx_idx(rx_idx), .rx_end(rx_end),
        .tx_req(tx_req), .tx_type(tx_type), .tx_len(tx_len),
        .tx_idx(tx_idx), .tx_byte(tx_byte), .tx_done(tx_done));

    wire core_rst = por | loading;          // the core proper

    // ---- ROM: 4 KiB block RAM, written by 0x07 frames, read by the core
    reg [7:0]  rom [0:4095];
    reg [12:0] pc;
    reg [7:0]  rom_q;
    always @(posedge sys_clk) begin
        if (rom_we && rom_addr < 24'd4096) rom[rom_addr[11:0]] <= rom_data;
        rom_q <= rom[pc[11:0]];
    end
    // Stand-in "core": held in reset while loading, then sums the loaded bytes
    // once. After a load, rom_addr is the byte count.
    reg [7:0] sum;
    reg       q_ok;                         // rom_q holds a byte to add
    always @(posedge sys_clk)
        if (core_rst) begin
            pc <= 13'd0; q_ok <= 1'b0; sum <= 8'd0;
        end else begin
            if (!pc[12] && {11'd0, pc} < rom_addr) pc <= pc + 1'b1;
            q_ok <= !pc[12] && {11'd0, pc} < rom_addr;
            if (q_ok) sum <= sum + rom_q;
        end

    // ---- echo: store a 0x7e payload, then send it back
    // Count bytes yourself. rx_end arrives in the same cycle as the last
    // rx_valid, and for a frame with no payload in the same cycle as rx_start,
    // so the count at rx_end is taken from the "now" value, not the register.
    reg [7:0]  ebuf [0:255];
    reg [8:0]  ecount;                      // 0..256 bytes stored
    reg [7:0]  ebuf_q;
    wire       take       = rx_valid && rx_type == 8'h7e && !ecount[8];
    wire [8:0] ecount_now = rx_start ? 9'd0 : ecount + {8'd0, take};
    always @(posedge sys_clk) begin
        if (take) ebuf[ecount[7:0]] <= rx_data;
        ebuf_q <= ebuf[tx_idx[7:0]];        // registered read: the link allows it
                                            // (tx_len <= 256, so tx_idx[10:8] is 0)
    end
    // Keep muxes after the RAM's output register, or it will not map to BSRAM.
    assign tx_byte = (tx_type == 8'h7d) ? sum : ebuf_q;

    always @(posedge sys_clk)
        if (por) begin
            ecount <= 9'd0; tx_req <= 1'b0; tx_type <= 8'h00; tx_len <= 11'd0;
        end else begin
            ecount <= ecount_now;
            if (tx_done) tx_req <= 1'b0;
            // a request arriving while a reply is in flight is dropped
            else if (rx_end && !tx_req && rx_type == 8'h7e) begin
                tx_type <= 8'h7e; tx_len <= {2'b00, ecount_now}; tx_req <= 1'b1;
            end else if (rx_end && !tx_req && rx_type == 8'h7d) begin
                tx_type <= 8'h7d; tx_len <= 11'd1;                tx_req <= 1'b1;
            end
        end
endmodule
`default_nettype wire
