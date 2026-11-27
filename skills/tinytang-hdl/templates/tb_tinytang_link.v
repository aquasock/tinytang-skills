// Self-checking bench for tinytang_link.v (contract: see tinytang-sim).
// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
`default_nettype none
module tb_tinytang_link;
    localparam real    BIT_NS = 500.0;          // 2 Mbaud
    localparam [7:0]   ID     = 8'h7f;          // the module's default CORE_ID

    reg clk = 0;
    always #10 clk = ~clk;                      // 50 MHz
    reg rst = 1;

    reg  host_tx = 1'b1;                        // host -> core
    wire core_tx;
    wire overlay, loading, rom_we, rx_start, rx_valid, rx_end, tx_done;
    wire [7:0]  rom_data, rx_type, rx_data;
    wire [23:0] rom_addr;
    wire [15:0] joy1, joy2;
    wire [10:0] rx_idx, tx_idx;
    reg         tx_req = 0;
    reg  [7:0]  tx_type = 0;
    reg  [10:0] tx_len = 0;
    reg  [7:0]  tx_byte = 0;

    tinytang_link dut (
        .clk(clk), .rst(rst), .uart_rx(host_tx), .uart_tx(core_tx),
        .overlay(overlay), .loading(loading), .rom_we(rom_we), .rom_data(rom_data),
        .rom_addr(rom_addr), .joy1(joy1), .joy2(joy2),
        .rx_start(rx_start), .rx_type(rx_type), .rx_valid(rx_valid), .rx_data(rx_data),
        .rx_idx(rx_idx), .rx_end(rx_end),
        .tx_req(tx_req), .tx_type(tx_type), .tx_len(tx_len), .tx_idx(tx_idx),
        .tx_byte(tx_byte), .tx_done(tx_done));

    integer errors = 0, checks = 0;
    task check(input cond, input [8*64-1:0] what);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL @%0t: %0s", $time, what);
            end
        end
    endtask

    // ---------------------------------------------------- host UART (sender)
    real bit_ns = BIT_NS;
    task send_byte(input [7:0] v);
        integer i;
        begin
            host_tx = 0; #(bit_ns);
            for (i = 0; i < 8; i = i + 1) begin host_tx = v[i]; #(bit_ns); end
            host_tx = 1; #(bit_ns);
        end
    endtask
    reg [7:0] f [0:2047];
    task send_frame(input [7:0] typ, input integer n);   // payload in f[0..n-1]
        integer i;
        begin
            send_byte(8'hAA); send_byte((n + 1) >> 8); send_byte((n + 1) & 8'hff);
            send_byte(typ);
            for (i = 0; i < n; i = i + 1) send_byte(f[i]);
        end
    endtask

    // ---------------------------------------------------- host UART (receiver)
    reg [7:0] rxq [$];
    initial begin : rx_model
        integer i;
        reg [7:0] v;
        forever begin
            @(negedge core_tx);
            #(BIT_NS / 2);
            if (core_tx) begin
                errors = errors + 1; $display("FAIL: core TX glitch at %0t", $time);
            end else begin
                for (i = 0; i < 8; i = i + 1) begin #(BIT_NS); v[i] = core_tx; end
                #(BIT_NS);
                if (!core_tx) begin
                    errors = errors + 1; $display("FAIL: core TX framing error");
                end
                rxq.push_back(v);
            end
        end
    end
    task expect_bytes(input integer n, input [8*5*8-1:0] want, input [8*64-1:0] what);
        integer i, t;   // want: up to 40 bytes, most significant first
        begin
            t = 0;
            while (rxq.size() < n && t < 4000) begin #(BIT_NS); t = t + 1; end
            check(rxq.size() >= n, what);
            for (i = 0; i < n && rxq.size() > 0; i = i + 1)
                check(rxq.pop_front() == want[8*(n-1-i) +: 8], what);
        end
    endtask
    task expect_id(input [8*64-1:0] what);
        expect_bytes(5, {8'hAA, 8'h00, 8'h02, 8'h01, ID}, what);
    endtask

    // ---------------------------------------------------- DUT output monitors
    reg [31:0] romq [$];                        // {addr, data}
    reg [31:0] payq [$];                        // {type, idx, data}
    integer starts = 0, ends = 0, dones = 0;
    always @(posedge clk) begin
        if (rom_we)   romq.push_back({rom_addr, rom_data});
        if (rx_valid) payq.push_back({rx_type, 5'd0, rx_idx, rx_data});
        if (rx_start) starts = starts + 1;
        if (rx_end)   ends = ends + 1;
        if (tx_done)  dones = dones + 1;
    end

    // user TX source: registered read of tx_idx, as from a block RAM
    reg [7:0] txmem [0:15];
    always @(posedge clk) tx_byte <= txmem[tx_idx[3:0]];
    always @(posedge clk) if (tx_done) tx_req <= 1'b0;

    // ---------------------------------------------------- watchdog
    initial begin
        #50_000_000;
        $display("watchdog: bench hung");
        $display("RESULT: FAIL");
        $finish;
    end

    integer i, n, k, base;
    reg [31:0] e;
    initial begin
        repeat (20) @(posedge clk);
        rst = 0;
        repeat (20) @(posedge clk);

        check(overlay === 1'b1 && loading === 1'b0, "reset state: overlay on, not loading");

        // 1. ID request
        send_frame(8'h01, 0);
        expect_id("ID reply");

        // 2. overlay
        f[0] = 8'h00; send_frame(8'h08, 1); #2000;
        check(overlay === 1'b0, "overlay off");
        f[0] = 8'h01; send_frame(8'h08, 1); #2000;
        check(overlay === 1'b1, "overlay on");

        // 3. load: state 1, two ROM frames, state 0; then a second load restarts at 0
        f[0] = 8'h01; send_frame(8'h06, 1); #2000;
        check(loading === 1'b1, "loading set");
        base = 0;
        for (k = 0; k < 2; k = k + 1) begin
            n = k ? 300 : 37;
            for (i = 0; i < n; i = i + 1) f[i] = $random;
            send_frame(8'h07, n); #2000;
            check(romq.size() == n, "ROM byte count");
            for (i = 0; i < n && romq.size() > 0; i = i + 1) begin
                e = romq.pop_front();
                check(e == {base[23:0] + i[23:0], f[i]}, "ROM address/data");
            end
            base = base + n;
        end
        f[0] = 8'h00; send_frame(8'h06, 1); #2000;
        check(loading === 1'b0, "loading cleared");
        f[0] = 8'h02; send_frame(8'h06, 1);
        for (i = 0; i < 5; i = i + 1) f[i] = 8'hc0 + i;
        send_frame(8'h07, 5); #2000;
        for (i = 0; i < 5; i = i + 1) begin
            e = romq.pop_front();
            check(e == {i[23:0], 8'hc0 + i[7:0]}, "second load restarts at 0");
        end
        f[0] = 8'h00; send_frame(8'h06, 1); #2000;

        // 4. joystick words
        f[0] = 8'h12; f[1] = 8'h34; f[2] = 8'h56; f[3] = 8'h78;
        send_frame(8'h09, 4); #2000;
        check(joy1 === 16'h1234 && joy2 === 16'h5678, "joystick words");

        // 5. unknown type on the generic port; nothing else changes
        payq.delete(); starts = 0; ends = 0;
        f[0] = 8'h11; f[1] = 8'h22; f[2] = 8'h33;
        send_frame(8'h14, 3); #2000;
        check(payq.size() == 3 && starts == 1 && ends == 1, "generic frame shape");
        for (i = 0; i < 3 && payq.size() > 0; i = i + 1)
            check(payq.pop_front() == {8'h14, 5'd0, i[10:0], f[i]}, "generic bytes");
        check(joy1 === 16'h1234 && overlay === 1'b1 && loading === 1'b0, "unknown type is inert");

        // 6. a length high byte >= 8 is not a frame: resync on the next AA
        send_byte(8'hAA); send_byte(8'h09);
        send_frame(8'h01, 0);
        expect_id("resync after bad length");

        // 7. truncated frame, then silence longer than RESYNC_US
        send_byte(8'hAA); send_byte(8'h00); send_byte(8'h05); send_byte(8'h09);
        #600_000;
        send_frame(8'h01, 0);
        expect_id("resync after timeout");

        // 8. user frame, with an ID request arriving while it is in flight
        for (i = 0; i < 4; i = i + 1) txmem[i] = 8'h90 + i;
        dones = 0;
        @(posedge clk); tx_type <= 8'h03; tx_len <= 11'd4; tx_req <= 1'b1;
        #1000;
        send_frame(8'h01, 0);
        expect_bytes(8, {8'hAA, 8'h00, 8'h05, 8'h03, 8'h90, 8'h91, 8'h92, 8'h93}, "user frame");
        expect_id("ID after user frame");
        check(dones == 1, "one tx_done per frame");

        // 9. empty user frame
        @(posedge clk); tx_type <= 8'h21; tx_len <= 11'd0; tx_req <= 1'b1;
        expect_bytes(4, {8'hAA, 8'h00, 8'h01, 8'h21}, "empty user frame");
        #2000;
        check(rxq.size() == 0 && tx_req == 1'b0, "nothing extra sent");

        // 10. baud tolerance: host 3% fast and 3% slow
        bit_ns = BIT_NS * 0.97; send_frame(8'h01, 0); expect_id("host 3% fast");
        f[0] = 8'h00; send_frame(8'h08, 1); #2000; check(overlay === 1'b0, "3% fast payload");
        bit_ns = BIT_NS * 1.03; send_frame(8'h01, 0); expect_id("host 3% slow");
        f[0] = 8'hff; send_frame(8'h08, 1); #2000; check(overlay === 1'b1, "3% slow payload");
        bit_ns = BIT_NS;

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0 && checks > 0) $display("RESULT: PASS");
        else                           $display("RESULT: FAIL");
        $finish;
    end
endmodule
`default_nettype wire
