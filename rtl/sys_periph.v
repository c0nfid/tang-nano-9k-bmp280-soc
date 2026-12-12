// SYS: светодиоды, пользовательская кнопка, счётчик миллисекунд, идентификатор.
module sys_periph #(
    parameter CLK_HZ = 27_000_000,
    parameter MS_DIV = CLK_HZ / 1000        // тактов в одной «миллисекунде» (в симуляции можно уменьшить)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    input  wire [15:0] wdata,
    output reg  [15:0] rdata,
    input  wire        btn_n,               // кнопка, 0 = нажата (асинхронный вход)
    output reg  [3:0]  led                  // 1 = светодиод горит
);
    localparam SYS_ID = 16'h5216;

    // Счётчик миллисекунд
    reg [$clog2(MS_DIV)-1:0] div_cnt;
    reg [15:0] ms;
    always @(posedge clk) begin
        if (rst) begin
            div_cnt <= 0;
            ms      <= 16'd0;
        end else if (div_cnt == MS_DIV - 1) begin
            div_cnt <= 0;
            ms      <= ms + 1'b1;
        end else begin
            div_cnt <= div_cnt + 1'b1;
        end
    end
    wire ms_tick = (div_cnt == MS_DIV - 1);

    // Кнопка: синхронизация и антидребезг (состояние должно держаться 8 мс подряд)
    reg [1:0] btn_sync;
    reg [2:0] stable_cnt;
    reg       btn_raw_q, btn_pressed;
    always @(posedge clk) begin
        btn_sync <= {btn_sync[0], ~btn_n};
        if (rst) begin
            btn_raw_q   <= 1'b0;
            btn_pressed <= 1'b0;
            stable_cnt  <= 3'd0;
        end else begin
            btn_raw_q <= btn_sync[1];
            if (btn_sync[1] != btn_raw_q)
                stable_cnt <= 3'd0;
            else if (ms_tick) begin
                if (stable_cnt == 3'd7)
                    btn_pressed <= btn_raw_q;
                else
                    stable_cnt <= stable_cnt + 1'b1;
            end
        end
    end

    // Регистры на шине
    always @(posedge clk) begin
        if (rst) begin
            led   <= 4'd0;
            rdata <= 16'd0;
        end else begin
            if (sel && we && addr == 8'd0)
                led <= wdata[3:0];
            if (sel && re) begin
                case (addr)
                    8'd0:    rdata <= {12'd0, led};
                    8'd1:    rdata <= {15'd0, btn_pressed};
                    8'd2:    rdata <= ms;
                    8'd3:    rdata <= SYS_ID;
                    default: rdata <= 16'd0;
                endcase
            end
        end
    end
endmodule
