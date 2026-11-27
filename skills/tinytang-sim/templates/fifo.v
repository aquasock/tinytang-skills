// Example DUT for the bench template: a synchronous FIFO, written the way a
// block meant for this FPGA should be (one clock, synchronous reset, registered
// read so it can map to block RAM).
//
// The `ifdef MUTANT_*` lines are deliberate bugs. The manifest builds the
// bench once per mutant and expects each one to FAIL. A mutant that passes
// means the bench is blind to that bug.
module fifo #(
    parameter W = 8,
    parameter LOG2_DEPTH = 4
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         wr,
    input  wire [W-1:0] wdata,
    output wire         full,
    input  wire         rd,
    output reg  [W-1:0] rdata,      // valid the cycle after rd
    output wire         empty
);
    localparam DEPTH = 1 << LOG2_DEPTH;
    reg [W-1:0] mem [0:DEPTH-1];
    reg [LOG2_DEPTH:0] wp, rp;      // one extra bit tells full from empty

    assign empty = wp == rp;
`ifdef MUTANT_FULL
    assign full  = wp[LOG2_DEPTH-1:0] == rp[LOG2_DEPTH-1:0] && wp != rp && 1'b0;
`else
    assign full  = wp[LOG2_DEPTH-1:0] == rp[LOG2_DEPTH-1:0] && wp[LOG2_DEPTH] != rp[LOG2_DEPTH];
`endif

    always @(posedge clk) begin
        if (rst) begin
            wp <= 0;
            rp <= 0;
        end else begin
            if (wr && !full) begin
                mem[wp[LOG2_DEPTH-1:0]] <= wdata;
                wp <= wp + 1'b1;
            end
`ifdef MUTANT_READ
            if (rd && !empty) begin
                rdata <= mem[wp[LOG2_DEPTH-1:0]];
                rp <= rp + 1'b1;
            end
`else
            if (rd && !empty) begin
                rdata <= mem[rp[LOG2_DEPTH-1:0]];
                rp <= rp + 1'b1;
            end
`endif
        end
    end
endmodule
