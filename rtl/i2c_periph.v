// I2C-контроллер на шине ядра.
//   0 CTRL   (W): [10:8] команда, [7:0] байт для WRITE; при BUSY запись игнорируется
//   1 STATUS (R): [0] BUSY, [1] NACK
//   2 RXDATA (R): [7:0] байт последнего READ
module i2c_periph #(
    parameter CLK_HZ = 27_000_000,
    parameter I2C_HZ = 100_000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    input  wire [15:0] wdata,
    output reg  [15:0] rdata,
    output wire        scl_oe,
    output wire        sda_oe,
    input  wire        scl_in,
    input  wire        sda_in
);
    wire       busy, nack;
    wire [7:0] rxd;

    // Команда уходит в ведущий по тому же фронту, что и запись CTRL,
    // поэтому BUSY = 1 видно уже при чтении STATUS в следующем такте.
    wire ctrl_wr = sel & we & (addr == 8'h00);

    i2c_master #(.CLK_HZ(CLK_HZ), .I2C_HZ(I2C_HZ)) u_master (
        .clk       (clk),
        .rst       (rst),
        .cmd       (wdata[10:8]),
        .wdata     (wdata[7:0]),
        .cmd_valid (ctrl_wr),
        .busy      (busy),
        .nack      (nack),
        .rdata     (rxd),
        .scl_oe    (scl_oe),
        .sda_oe    (sda_oe),
        .scl_in    (scl_in),
        .sda_in    (sda_in)
    );

    always @(posedge clk) begin
        if (rst)
            rdata <= 16'h0000;
        else if (sel & re) begin
            case (addr)
            8'h01:   rdata <= {14'h0000, nack, busy};
            8'h02:   rdata <= {8'h00, rxd};
            default: rdata <= 16'h0000;
            endcase
        end
    end

    wire unused_ok = &{1'b0, wdata[15:11]};
endmodule
