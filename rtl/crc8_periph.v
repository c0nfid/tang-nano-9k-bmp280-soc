// Вычислитель CRC-8/SMBUS на шине.
//   0 INIT  W — CRC = 0
//   1 DATA  W — CRC = шаг(CRC, wdata[7:0]) за 1 такт
//   2 VALUE R — [7:0] текущее CRC
module crc8_periph (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    input  wire [15:0] wdata,
    output reg  [15:0] rdata
);
    localparam [7:0] R_INIT  = 8'h00,
                     R_DATA  = 8'h01,
                     R_VALUE = 8'h02;

    reg  [7:0] crc;
    wire [7:0] crc_next;

    crc8_byte u_step (
        .crc_in  (crc),
        .data    (wdata[7:0]),
        .crc_out (crc_next)
    );

    always @(posedge clk) begin
        if (rst)
            crc <= 8'h00;
        else if (sel && we) begin
            if (addr == R_INIT)
                crc <= 8'h00;
            else if (addr == R_DATA)
                crc <= crc_next;
        end
    end

    always @(posedge clk) begin
        if (rst)
            rdata <= 16'h0000;
        else if (sel && re)
            rdata <= (addr == R_VALUE) ? {8'h00, crc} : 16'h0000;
    end

    // старший байт wdata не используется
    wire unused_ok = &{1'b0, wdata[15:8]};
endmodule
