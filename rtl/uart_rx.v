// Приёмник UART 8N1.
// Вход rx асинхронный: 2 триггера синхронизации. Начало кадра — спад линии,
// биты читаются в середине. valid / frame_err — стробы длительностью 1 такт.
// После ошибки стоп-бита новый кадр ищется только после возврата линии в 1.
module uart_rx #(
    parameter CLK_HZ = 27_000_000,
    parameter BAUD   = 115200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       rx,
    output reg  [7:0] data,
    output reg        valid,
    output reg        frame_err
);
    localparam integer  DIV     = CLK_HZ / BAUD;  // тактов на бит
    localparam integer  CW      = $clog2(DIV);
    localparam integer  DIV_M1  = DIV - 1;
    localparam integer  HALF_M1 = DIV / 2 - 1;    // до середины старт-бита

    localparam [1:0] S_IDLE  = 2'd0,
                     S_START = 2'd1,
                     S_DATA  = 2'd2,
                     S_STOP  = 2'd3;

    reg          rx_s1, rx_s2;   // синхронизатор
    reg          rx_d;           // задержанный rx_s2 для поиска спада
    reg [1:0]    st;
    reg [CW-1:0] cnt;
    reg [2:0]    nbit;
    reg [7:0]    shreg;

    always @(posedge clk) begin
        if (rst) begin
            rx_s1     <= 1'b1;
            rx_s2     <= 1'b1;
            rx_d      <= 1'b1;
            st        <= S_IDLE;
            cnt       <= {CW{1'b0}};
            nbit      <= 3'd0;
            shreg     <= 8'h00;
            data      <= 8'h00;
            valid     <= 1'b0;
            frame_err <= 1'b0;
        end else begin
            rx_s1     <= rx;
            rx_s2     <= rx_s1;
            rx_d      <= rx_s2;
            valid     <= 1'b0;
            frame_err <= 1'b0;

            case (st)
            S_IDLE:
                if (rx_d && !rx_s2) begin          // спад — возможный старт-бит
                    st  <= S_START;
                    cnt <= HALF_M1[CW-1:0];
                end
            S_START:
                if (cnt != 0)
                    cnt <= cnt - 1'b1;
                else if (!rx_s2) begin             // середина старт-бита: всё ещё 0
                    st   <= S_DATA;
                    cnt  <= DIV_M1[CW-1:0];
                    nbit <= 3'd0;
                end else
                    st <= S_IDLE;                  // короткая помеха
            S_DATA:
                if (cnt != 0)
                    cnt <= cnt - 1'b1;
                else begin
                    shreg <= {rx_s2, shreg[7:1]};  // младший бит первым
                    cnt   <= DIV_M1[CW-1:0];
                    nbit  <= nbit + 1'b1;
                    if (nbit == 3'd7)
                        st <= S_STOP;
                end
            default: // S_STOP
                if (cnt != 0)
                    cnt <= cnt - 1'b1;
                else begin
                    st <= S_IDLE;                  // середина стоп-бита — сразу ждём новый старт
                    if (rx_s2) begin
                        data  <= shreg;
                        valid <= 1'b1;
                    end else
                        frame_err <= 1'b1;
                end
            endcase
        end
    end
endmodule
