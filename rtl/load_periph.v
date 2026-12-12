// Управление нагрузкой: ШИМ (8 бит, ≈1 кГц) и дискретный выход.
module load_periph #(
    parameter CLK_HZ = 27_000_000,
    parameter PWM_HZ = 1000,
    parameter PWM_DIV = CLK_HZ / (PWM_HZ * 256)   // делитель такта для счётчика ШИМ
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    input  wire [15:0] wdata,
    output reg  [15:0] rdata,
    output reg         load_on,             // дискретный выход
    output reg         load_pwm             // выход ШИМ
);
    reg [7:0] duty;

    // Регистры на шине
    always @(posedge clk) begin
        if (rst) begin
            duty    <= 8'd0;
            load_on <= 1'b0;
            rdata   <= 16'd0;
        end else begin
            if (sel && we) begin
                if (addr == 8'd0) duty    <= wdata[7:0];
                if (addr == 8'd1) load_on <= wdata[0];
            end
            if (sel && re) begin
                case (addr)
                    8'd0:    rdata <= {8'd0, duty};
                    8'd1:    rdata <= {15'd0, load_on};
                    default: rdata <= 16'd0;
                endcase
            end
        end
    end

    // Генератор ШИМ: счётчик 0..255, выход = 1 пока счётчик < скважности
    reg [$clog2(PWM_DIV+1)-1:0] pre;
    reg [7:0] cnt;
    always @(posedge clk) begin
        if (rst) begin
            pre      <= 0;
            cnt      <= 8'd0;
            load_pwm <= 1'b0;
        end else begin
            if (pre >= PWM_DIV - 1) begin
                pre <= 0;
                cnt <= cnt + 1'b1;
            end else begin
                pre <= pre + 1'b1;
            end
            load_pwm <= (cnt < duty);
        end
    end
endmodule
