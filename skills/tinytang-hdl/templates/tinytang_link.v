// tinytang_link -- the FPGA side of the TinyTang <-> core UART link.
// SPDX-License-Identifier: MIT
//
// Drop this into a core and the TinyTang firmware can identify it, load data
// into it, hide its overlay and pass it controller input. Frames, both ways:
//
//     0xAA  len_hi  len_lo  type  payload[len-1]
//
// len is big-endian and counts the type byte. len_hi >= 8 is not a frame, so
// the parser drops back to hunting for 0xAA (that is how it resynchronises).
//
// Handled here (firmware -> core):
//   0x01            core ID request; answered with AA 00 02 01 CORE_ID
//   0x06 state      loading: non-zero holds `loading` high (keep your core in
//                   reset); the 1->0 edge is "start". rom_addr restarts at 0
//                   on the 0->1 edge.
//   0x07 data...    ROM/data bytes: one rom_we pulse per byte at rom_addr,
//                   which then increments.
//   0x08 on         overlay: bit 0. Resets to 1, as TinyTang cores do; the
//                   firmware sends 0 after a load. Ignore it if you have no OSD.
//   0x09 h1 h1 h2 h2  two 16-bit pad words, big-endian (SNES bit order, HOME
//                   in bit 12)
// Every frame, known or not, is also presented on the rx_* port byte by byte,
// so a core can implement more types without touching this file. All rx_*
// signals are one-cycle pulses; rx_type is valid with rx_start and stays until
// the next frame. rx_end coincides with the last rx_valid, or with rx_start
// when the frame has no payload, so count bytes combinationally if you need
// the length at rx_end (see link_demo_top.v).
//
// Core -> firmware: the ID reply is automatic. To send your own frame, hold
// tx_req high with tx_type/tx_len stable; the link reads payload byte i by
// setting tx_idx = i and sampling tx_byte two clocks later (so tx_byte may come
// from a registered RAM read), pulses tx_done at the end, and only then may
// tx_req drop or change. An ID request that arrives meanwhile is answered
// after the frame in flight.
//
// The link has its own reset: keep it out of the core's reset (`loading`),
// or a core held in reset could never be released.
`default_nettype none
module tinytang_link #(
    parameter integer CLK_HZ   = 50_000_000,
    parameter integer BAUD     = 2_000_000,
    parameter [7:0]   CORE_ID  = 8'h7f,
    parameter integer RESYNC_US = 500       // drop a frame after this long with no byte
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        uart_rx,
    output wire        uart_tx,

    output reg         overlay,
    output reg         loading,
    output reg         rom_we,
    output reg  [7:0]  rom_data,
    output reg  [23:0] rom_addr,
    output reg  [15:0] joy1,
    output reg  [15:0] joy2,

    output reg         rx_start,            // pulse: type byte of a frame received
    output reg  [7:0]  rx_type,             // valid from rx_start to the next frame
    output reg         rx_valid,            // pulse: rx_data is payload byte rx_idx
    output reg  [7:0]  rx_data,
    output reg  [10:0] rx_idx,
    output reg         rx_end,              // pulse: frame complete

    input  wire        tx_req,
    input  wire [7:0]  tx_type,
    input  wire [10:0] tx_len,              // payload bytes, 0..2046
    output reg  [10:0] tx_idx,
    input  wire [7:0]  tx_byte,
    output reg         tx_done
);
    localparam integer DIV    = CLK_HZ / BAUD;          // clocks per bit
    localparam integer RESYNC = CLK_HZ / 1_000_000 * RESYNC_US;
    localparam integer IW     = $clog2(RESYNC + 1);      // idle counter width
    localparam integer DIV_M1_I = DIV - 1;
    localparam integer DIV_H_I  = DIV / 2;
    localparam [15:0]   DIV_M1   = DIV_M1_I[15:0];
    localparam [15:0]   DIV_H    = DIV_H_I[15:0];
    localparam [IW-1:0] RESYNC_N = RESYNC[IW-1:0];
    generate if (DIV < 8) begin : bad_params
        // Elaboration fails here on purpose: the UART needs >= 8 clocks per bit.
        tinytang_link_needs_CLK_HZ_at_least_8x_BAUD fail ();
    end endgenerate

    // ------------------------------------------------------------ UART RX
    reg [2:0] rx_sync;
    always @(posedge clk) rx_sync <= {rx_sync[1:0], uart_rx};
    wire rxd = rx_sync[2];

    reg [15:0] rx_cnt;
    reg [3:0]  rx_bit;          // 0 = start, 1..8 = data, 9 = stop
    reg        rx_busy;
    reg [7:0]  rx_shift;
    reg        byte_ok;         // one-clock pulse: rx_shift holds a byte
    always @(posedge clk) begin
        byte_ok <= 1'b0;
        if (rst) begin
            rx_busy <= 1'b0;
        end else if (!rx_busy) begin
            if (!rxd) begin     // falling edge of a start bit
                rx_busy <= 1'b1;
                rx_bit  <= 4'd0;
`ifdef MUTANT_SAMPLE
                rx_cnt  <= 16'd1;                       // samples at the bit's edge
`else
                rx_cnt  <= DIV_H;                     // first sample mid-bit
`endif
            end
        end else if (rx_cnt != 0) begin
            rx_cnt <= rx_cnt - 1'b1;
        end else begin
            rx_cnt <= DIV_M1;
            rx_bit <= rx_bit + 1'b1;
            if (rx_bit == 4'd0) begin
                if (rxd) rx_busy <= 1'b0;               // glitch, not a start bit
            end else if (rx_bit <= 4'd8) begin
                rx_shift <= {rxd, rx_shift[7:1]};       // LSB first
            end else begin
                rx_busy <= 1'b0;
                byte_ok <= rxd;                         // drop framing errors
            end
        end
    end

    // ------------------------------------------------------------ frame parser
    localparam [2:0] P_MAGIC = 3'd0, P_LEN1 = 3'd1, P_LEN2 = 3'd2, P_TYPE = 3'd3, P_BODY = 3'd4;
    reg [2:0]  pst;
    reg [2:0]  len_hi;
    reg [10:0] remain;          // payload bytes still to come
    reg [IW-1:0] idle;
    reg        id_pending;
    reg        id_taken;        // from the TX side
    reg [10:0] bidx;            // index of the next payload byte
    wire [7:0] b = rx_shift;

    always @(posedge clk) begin
        rx_start <= 1'b0;
        rx_valid <= 1'b0;
        rx_end   <= 1'b0;
        rom_we   <= 1'b0;
        if (rom_we)   rom_addr   <= rom_addr + 1'b1;     // after the write's own cycle
        if (id_taken) id_pending <= 1'b0;
        if (rst) begin
            pst        <= P_MAGIC;
            overlay    <= 1'b1;
            loading    <= 1'b0;
            rom_addr   <= 24'd0;
            joy1       <= 16'd0;
            joy2       <= 16'd0;
            id_pending <= 1'b0;
            idle       <= {IW{1'b0}};
            rx_type    <= 8'd0;
            rx_idx     <= 11'd0;
        end else if (byte_ok) begin
            idle <= {IW{1'b0}};
            case (pst)
            P_MAGIC: if (b == 8'hAA) pst <= P_LEN1;
`ifdef MUTANT_LEN
            P_LEN1: begin len_hi <= b[2:0]; pst <= P_LEN2; end
`else
            P_LEN1: if (b >= 8'd8) pst <= P_MAGIC;
                    else begin len_hi <= b[2:0]; pst <= P_LEN2; end
`endif
            P_LEN2: if ({len_hi, b} == 11'd0) pst <= P_MAGIC;
                    else begin remain <= {len_hi, b} - 1'b1; pst <= P_TYPE; end
            P_TYPE: begin
                rx_type  <= b;
                bidx     <= 11'd0;
                rx_start <= 1'b1;
                if (remain == 11'd0) begin
                    rx_end <= 1'b1;
                    pst    <= P_MAGIC;
                    if (b == 8'h01) id_pending <= 1'b1;
                end else begin
                    pst <= P_BODY;
                end
            end
            default: begin      // P_BODY
                rx_valid <= 1'b1;
                rx_data  <= b;
                rx_idx   <= bidx;
                bidx     <= bidx + 1'b1;
                case (rx_type)
                8'h06: if (bidx == 11'd0) begin
                           if (b != 8'd0 && !loading) rom_addr <= 24'd0;
                           loading <= (b != 8'd0);
                       end
                8'h07: begin
                           rom_we   <= 1'b1;
                           rom_data <= b;
                       end
                8'h08: if (bidx == 11'd0) overlay <= b[0];
                8'h09: case (bidx)
                           11'd0: joy1[15:8] <= b;
                           11'd1: joy1[7:0]  <= b;
                           11'd2: joy2[15:8] <= b;
                           11'd3: joy2[7:0]  <= b;
                           default: ;
                       endcase
                default: ;
                endcase
                remain <= remain - 1'b1;
                if (remain == 11'd1) begin
                    rx_end <= 1'b1;
                    pst    <= P_MAGIC;
                end
            end
            endcase
        end else if (pst != P_MAGIC) begin
            if (idle == RESYNC_N) pst <= P_MAGIC;
            else idle <= idle + 1'b1;
        end
    end
    // ------------------------------------------------------------ UART TX
    reg [9:0]  tx_shift;
    reg [3:0]  tx_left;         // bits still to shift out
    reg [15:0] tx_cnt;
    reg        tx_go;
    reg [7:0]  tx_in;
    wire       tx_ready = (tx_left == 4'd0) && !tx_go;
    assign uart_tx = tx_shift[0];
    always @(posedge clk) begin
        if (rst) begin
            tx_shift <= 10'h3ff;
            tx_left  <= 4'd0;
            tx_cnt   <= 16'd0;
        end else if (tx_go) begin
            tx_shift <= {1'b1, tx_in, 1'b0};
            tx_left  <= 4'd10;
            tx_cnt   <= DIV_M1;
        end else if (tx_left != 4'd0) begin
            if (tx_cnt != 0) begin
                tx_cnt <= tx_cnt - 1'b1;
            end else begin
                tx_cnt   <= DIV_M1;
                tx_shift <= {1'b1, tx_shift[9:1]};
                tx_left  <= tx_left - 1'b1;
            end
        end
    end

    // ------------------------------------------------------------ TX frames
    localparam [1:0] T_IDLE = 2'd0, T_BYTE = 2'd1, T_WAIT = 2'd2, T_FETCH = 2'd3;
    reg [1:0]  tst;
    reg        t_user;          // the frame in flight is the user's
    reg [11:0] t_pos;           // 0 magic, 1 len_hi, 2 len_lo, 3 type, 4.. payload
    reg [11:0] t_last;
    reg [10:0] t_flen;          // frame length field = payload + 1
    reg [7:0]  t_type;
    reg [1:0]  t_fetch;
    always @(posedge clk) begin
        tx_go    <= 1'b0;
        tx_done  <= 1'b0;
        id_taken <= 1'b0;
        if (rst) begin
            tst    <= T_IDLE;
            tx_idx <= 11'd0;
        end else case (tst)
        T_IDLE: if (id_pending && !id_taken) begin
                t_user   <= 1'b0;
                t_type   <= 8'h01;
                t_flen   <= 11'd2;
                t_last   <= 12'd4;
                t_pos    <= 12'd0;
                id_taken <= 1'b1;
                tst      <= T_BYTE;
            end else if (tx_req && !tx_done) begin
                t_user <= 1'b1;
                t_type <= tx_type;
                t_flen <= tx_len + 1'b1;
                t_last <= {1'b0, tx_len} + 12'd3;
                t_pos  <= 12'd0;
                tst    <= T_BYTE;
            end
        T_BYTE: if (tx_ready) begin
                case (t_pos)
                12'd0: begin tx_in <= 8'hAA; tx_go <= 1'b1; tst <= T_WAIT; end
                12'd1: begin tx_in <= {5'd0, t_flen[10:8]}; tx_go <= 1'b1; tst <= T_WAIT; end
                12'd2: begin tx_in <= t_flen[7:0]; tx_go <= 1'b1; tst <= T_WAIT; end
                12'd3: begin tx_in <= t_type; tx_go <= 1'b1; tst <= T_WAIT; end
                default: if (t_user) begin
                    tx_idx  <= t_pos[10:0] - 11'd4;
                    t_fetch <= 2'd2;
                    tst     <= T_FETCH;
                end else begin
                    tx_in <= CORE_ID; tx_go <= 1'b1; tst <= T_WAIT;
                end
                endcase
            end
        T_FETCH: if (t_fetch != 2'd0) begin
                t_fetch <= t_fetch - 1'b1;
            end else begin
                tx_in <= tx_byte; tx_go <= 1'b1; tst <= T_WAIT;
            end
        default: begin      // T_WAIT: byte handed to the UART
            if (t_pos == t_last) begin
                if (t_user) tx_done <= 1'b1;
                tst <= T_IDLE;
            end else begin
                t_pos <= t_pos + 1'b1;
                tst   <= T_BYTE;
            end
        end
        endcase
    end
endmodule
`default_nettype wire
