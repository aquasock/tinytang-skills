// Self-checking bench for link_demo_top.v: the integration, end to end over the
// serial line. Same contract as tb_tinytang_link.v.
// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
`default_nettype none
module tb_link_demo;
    localparam real BIT_NS = 500.0;             // 2 Mbaud

    reg clk = 0;
    always #10 clk = ~clk;                      // 50 MHz
    reg  host_tx = 1'b1;
    wire core_tx;

    link_demo_top dut (.sys_clk(clk), .uart_rx(host_tx), .uart_tx(core_tx));

    integer errors = 0, checks = 0;
    task check(input cond, input [8*48-1:0] what);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL @%0t: %0s", $time, what); end
        end
    endtask

    task send_byte(input [7:0] v);
        integer i;
        begin
            host_tx = 0; #(BIT_NS);
            for (i = 0; i < 8; i = i + 1) begin host_tx = v[i]; #(BIT_NS); end
            host_tx = 1; #(BIT_NS);
        end
    endtask
    reg [7:0] f [0:299];
    task send_frame(input [7:0] typ, input integer n);
        integer i;
        begin
            send_byte(8'hAA); send_byte((n + 1) >> 8); send_byte((n + 1) & 8'hff);
            send_byte(typ);
            for (i = 0; i < n; i = i + 1) send_byte(f[i]);
        end
    endtask

    reg [7:0] rxq [$];
    initial begin : rx_model
        integer i;
        reg [7:0] v;
        forever begin
            @(negedge core_tx);
            #(BIT_NS / 2);
            if (!core_tx) begin
                for (i = 0; i < 8; i = i + 1) begin #(BIT_NS); v[i] = core_tx; end
                #(BIT_NS);
                rxq.push_back(v);
            end
        end
    end
    // expect a frame: AA, len, type, then payload f[0..n-1]
    task expect_frame(input [7:0] typ, input integer n, input [8*48-1:0] what);
        integer i, t;
        begin
            t = 0;
            while (rxq.size() < n + 4 && t < 8000) begin #(BIT_NS); t = t + 1; end
            if (rxq.size() != n + 4) begin : dump
                integer j;
                $write("  got %0d bytes:", rxq.size());
                for (j = 0; j < rxq.size(); j = j + 1) $write(" %02x", rxq[j]);
                $write("\n");
            end
            check(rxq.size() == n + 4, what);
            if (rxq.size() == n + 4) begin
                check(rxq.pop_front() == 8'hAA, what);
                check(rxq.pop_front() == (n + 1) >> 8, what);
                check(rxq.pop_front() == ((n + 1) & 8'hff), what);
                check(rxq.pop_front() == typ, what);
                for (i = 0; i < n; i = i + 1) check(rxq.pop_front() == f[i], what);
            end
            rxq.delete();
        end
    endtask

    initial begin
        #50_000_000;
        $display("watchdog: bench hung");
        $display("RESULT: FAIL");
        $finish;
    end

    integer i, n;
    reg [7:0] sum;
    initial begin
        #1_500_000;                             // past the 1.3 ms power-on reset

        send_frame(8'h01, 0);
        f[0] = 8'h7f; expect_frame(8'h01, 1, "core ID");

        for (i = 0; i < 3; i = i + 1) f[i] = "A" + i;
        send_frame(8'h7e, 3);
        expect_frame(8'h7e, 3, "echo ABC");

        send_frame(8'h7e, 0);
        expect_frame(8'h7e, 0, "empty echo");

        for (n = 300; n > 0; n = n - 297) begin  // two loads: 300 bytes, then 3
            f[0] = 8'h01; send_frame(8'h06, 1);
            sum = 0;
            for (i = 0; i < n; i = i + 1) begin f[i] = $random; sum = sum + f[i]; end
            send_frame(8'h07, n);
            f[0] = 8'h00; send_frame(8'h06, 1);
            #20_000;                            // the core sums n bytes
            send_frame(8'h7d, 0);
            f[0] = sum; expect_frame(8'h7d, 1, "status = sum of loaded bytes");
        end

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0 && checks > 0) $display("RESULT: PASS");
        else                           $display("RESULT: FAIL");
        $finish;
    end
endmodule
`default_nettype wire
