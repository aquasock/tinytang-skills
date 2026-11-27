// Self-checking bench template. Copy it, rename it, and replace the stimulus
// and the model.
//
// The contract with run_benches.sh:
//   * print exactly one "RESULT: PASS" or "RESULT: FAIL" line, then $finish;
//   * a watchdog ends a hung bench with RESULT: FAIL, so "no RESULT line"
//     only ever means it did not compile or crashed.
//
// The pattern: drive random legal stimulus, keep a reference model in plain
// behavioural code (here a queue), and compare every output the DUT produces
// against the model. Count both checks and errors. A bench that made 0 checks
// has not passed.
`timescale 1ns/1ps
`default_nettype none
module tb_fifo;
    localparam W = 8, LOG2_DEPTH = 4, DEPTH = 1 << LOG2_DEPTH;
    localparam CYCLES = 20000;

    reg clk = 0;
    always #5 clk = ~clk;                       // 100 MHz; period is arbitrary in RTL sim

    reg rst = 1, wr = 0, rd = 0;
    reg  [W-1:0] wdata = 0;
    wire [W-1:0] rdata;
    wire full, empty;

    // A post-synthesis netlist has no parameters left: build with -DGATE.
`ifdef GATE
    fifo dut (
`else
    fifo #(.W(W), .LOG2_DEPTH(LOG2_DEPTH)) dut (
`endif
        .clk(clk), .rst(rst), .wr(wr), .wdata(wdata), .full(full),
        .rd(rd), .rdata(rdata), .empty(empty));

    // Reference model.
    reg [W-1:0] model [$];
    reg [W-1:0] expect_q;
    reg         expect_valid = 0;
    integer errors = 0, checks = 0, seen_full = 0, cycle = 0;
    integer seed = 1;

    task automatic fail(input [8*64-1:0] what);
        begin
            errors = errors + 1;
            if (errors <= 10) $display("ERROR @%0t cycle %0d: %0s", $time, cycle, what);
        end
    endtask

    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (!rst) begin
            // Check last cycle's read (registered output).
            if (expect_valid) begin
                checks = checks + 1;
                if (rdata !== expect_q) begin
                    fail("rdata mismatch");
                    $display("        got %02x expected %02x", rdata, expect_q);
                end
            end
            // Flags against the model.
            if (empty !== (model.size() == 0)) fail("empty flag wrong");
            if (full  !== (model.size() == DEPTH)) fail("full flag wrong");
            if (full) seen_full = seen_full + 1;
            // Update the model with what the DUT accepts this edge. Decide both
            // from the size before the edge, as the DUT does.
            begin : accept
                integer n;
                n = model.size();
                expect_valid <= rd && n != 0;
                if (rd && n != 0) expect_q <= model.pop_front();
                if (wr && n != DEPTH) model.push_back(wdata);
            end
        end
    end

    // Stimulus: change inputs on the falling edge so they are stable at posedge.
    // The write/read bias drifts so the FIFO visits both full and empty.
    always @(negedge clk) begin
        wr    <= ($random(seed) & 7) < ((cycle / 1000) % 2 ? 6 : 2);
        rd    <= ($random(seed) & 7) < ((cycle / 1000) % 2 ? 2 : 6);
        wdata <= $random(seed);
    end

    initial begin
        if ($value$plusargs("seed=%d", seed)) $display("seed %0d", seed);
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 0;
        repeat (CYCLES) @(posedge clk);
        if (checks == 0) fail("no read was ever checked");
        if (seen_full == 0) fail("stimulus never filled the FIFO");
        $display("%0d checks, %0d errors", checks, errors);
        $display("RESULT: %s", errors == 0 ? "PASS" : "FAIL");
        $finish;
    end

    initial begin                               // watchdog
        #(CYCLES * 10 * 2 + 1000);
        $display("ERROR: watchdog");
        $display("RESULT: FAIL");
        $finish;
    end
endmodule
`default_nettype wire
