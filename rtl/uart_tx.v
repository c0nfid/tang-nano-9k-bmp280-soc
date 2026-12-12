// Передатчик UART 8N1.
// Байт защёлкивается по start, если busy = 0 (start при busy = 1 игнорируется).
// busy поднимается в такте после start и снимается после полного стоп-бита.
module uart_tx #(
    parameter CLK_HZ = 27_000_000,
    parameter BAUD   = 115200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] data,
    input  wire       start,
    output wire       busy,
    output reg        tx
);
    localparam integer  DIV    = CLK_HZ / BAUD;   // тактов на бит (234 при 27 МГц / 115200)
    localparam integer  CW     = $clog2(DIV);
    localparam integer  DIV_M1 = DIV - 1;

    reg [CW-1:0] cnt;     // отсчёт длительности текущего бита
    reg [8:0]    shreg;   // оставшиеся биты: данные (младший первым) + стоп-бит
    reg [3:0]    nbits;   // сколько бит ещё выдать после текущего
    reg          busy_r;

    assign busy = busy_r;

    always @(posedge clk) begin
        if (rst) begin
            tx     <= 1'b1;
            busy_r <= 1'b0;
            cnt    <= {CW{1'b0}};
            shreg  <= 9'h1FF;
            nbits  <= 4'd0;
        end else if (!busy_r) begin
            if (start) begin
                tx     <= 1'b0;            // старт-бит
                shreg  <= {1'b1, data};
                nbits  <= 4'd9;
                cnt    <= DIV_M1[CW-1:0];
                busy_r <= 1'b1;
            end
        end else if (cnt != 0) begin
            cnt <= cnt - 1'b1;
        end else if (nbits != 0) begin
            tx     <= shreg[0];            // следующий бит
            shreg  <= {1'b1, shreg[8:1]};
            nbits  <= nbits - 1'b1;
            cnt    <= DIV_M1[CW-1:0];
        end else begin
            busy_r <= 1'b0;                // стоп-бит выдан полностью
        end
    end
endmodule
