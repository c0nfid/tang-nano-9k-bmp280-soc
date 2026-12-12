// Вычислитель компенсации BMP280: 32-битные целочисленные формулы Bosch
// (BST-BMP280-DS001, п. 8.2: bmp280_compensate_T_int32 / bmp280_compensate_P_int32).
// Семантика C int32/uint32 повторена побитно: произведения и суммы — младшие 32 бита,
// >> над знаковыми — арифметический (функция sra), над беззнаковыми — логический.
//
// Автомат: один шаг формулы — одно состояние. Общий умножитель 32x32 (младшие 32 бита,
// знак на них не влияет) — при синтезе блок DSP MULT36X36. Операнды выбираются по
// состоянию и защёлкиваются в ma_q/mb_q, поэтому шаг с умножением занимает 2 такта
// (ph = 0 — защёлкивание, ph = 1 — результат): в пути через DSP нет мультиплексора.
// Два деления выполняет последовательный делитель divu32. done приходит через
// 101 такт после такта start (через 60 при var1 == 0).
//
// Входы calib/adc_T/adc_P читаются во время расчёта и должны быть стабильны при busy = 1.
// T всегда помещается в int16: |var1| <= 2^20, |var2| <= 2^17 => |T| <= 23040.
// p_dhpa = p_pa / 10 с насыщением до 16'hFFFF (p_pa может быть любым uint32).
// Выходы обновляются одновременно в такте done.
module bmp280_comp (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,       // запуск (принимается при busy = 0)
    input  wire [191:0] calib,       // байт i = регистр датчика 0x88 + i, биты [8i+7:8i]
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [19:0]  adc_T,       // биты [2:0] формулой не используются (adc_T>>3, >>4)
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [19:0]  adc_P,
    output wire         busy,
    output reg          done,        // строб 1 такт, выходы уже обновлены
    output reg  signed [15:0] t_out, // 0,01 °C
    output reg  [31:0]  p_pa,        // Па
    output reg  [15:0]  p_dhpa       // 0,1 гПа
);
    // ---- калибровочные коэффициенты, расширенные до 32 бит ----
    function [31:0] sx16;  // знаковое расширение signed short
        input [15:0] v;
        sx16 = {{16{v[15]}}, v};
    endfunction

    function [31:0] sra;   // арифметический сдвиг вправо (>> над int32 в C)
        input [31:0] v;
        input [4:0]  n;
        sra = $signed(v) >>> n;
    endfunction

    wire [31:0] dig_T1 = {16'd0, calib[15:0]};     // unsigned short
    wire [31:0] dig_T2 = sx16(calib[31:16]);
    wire [31:0] dig_T3 = sx16(calib[47:32]);
    wire [31:0] dig_P1 = {16'd0, calib[63:48]};    // unsigned short
    wire [31:0] dig_P2 = sx16(calib[79:64]);
    wire [31:0] dig_P3 = sx16(calib[95:80]);
    wire [15:0] dig_P4 = calib[111:96];            // нужен только как P4 << 16
    wire [31:0] dig_P5 = sx16(calib[127:112]);
    wire [31:0] dig_P6 = sx16(calib[143:128]);
    wire [31:0] dig_P7 = sx16(calib[159:144]);
    wire [31:0] dig_P8 = sx16(calib[175:160]);
    wire [31:0] dig_P9 = sx16(calib[191:176]);

    // ---- состояния (имена — по переменным формул Bosch) ----
    localparam [4:0]
        S_IDLE  = 5'd0,
        S_T1    = 5'd1,   // var1 = ((adc_T>>3) - (T1<<1)) * T2 >> 11
        S_T2    = 5'd2,   // var2 = (d*d) >> 12,  d = (adc_T>>4) - T1
        S_T3    = 5'd3,   // var2 = (var2 * T3) >> 14
        S_T4    = 5'd4,   // t_fine = var1 + var2
        S_P1    = 5'd5,   // var1 = (t_fine>>1) - 64000
        S_P2    = 5'd6,   // sq = (var1>>2) * (var1>>2)
        S_P3    = 5'd7,   // var2 = (sq>>11) * P6
        S_P4    = 5'd8,   // var2 += (var1 * P5) << 1
        S_P5    = 5'd9,   // var2 = (var2>>2) + (P4<<16)
        S_P6    = 5'd10,  // sq = (P3 * (sq>>13)) >> 3
        S_P7    = 5'd11,  // var1 = (sq + ((P2 * var1)>>1)) >> 18
        S_P8    = 5'd12,  // var1 = ((32768 + var1) * P1) >> 15
        S_P9    = 5'd13,  // var1 == 0 ? p = 0 : p = (1048576 - adc_P - (var2>>12)) * 3125
        S_DIV1  = 5'd14,  // запуск p / var1
        S_DIV1W = 5'd15,  // ожидание, p = частное (или частное * 2)
        S_P10   = 5'd16,  // sq = ((p>>3) * (p>>3)) >> 13   (беззнаково)
        S_P11   = 5'd17,  // var1 = (P9 * sq) >> 12
        S_P12   = 5'd18,  // var2 = ((p>>2) * P8) >> 13
        S_P13   = 5'd19,  // p = p + ((var1 + var2 + P7) >> 4)
        S_DIV2  = 5'd20,  // запуск p / 10
        S_DIV2W = 5'd21,  // ожидание
        S_FIN   = 5'd22;  // T = (t_fine*5 + 128) >> 8, выдача результатов

    reg [4:0]  st;
    reg        ph;      // такт внутри шага с умножением
    reg [31:0] var1, var2, t_fine, sq, p;

    assign busy = (st != S_IDLE);

    // ---- общий умножитель: выбор операндов по состоянию ----
    reg  [31:0] ma, mb;        // выбранные операнды (комбинационно)
    reg         mul;           // в этом состоянии нужно произведение
    reg  [31:0] ma_q, mb_q;    // защёлкнутые операнды
    wire [31:0] prod = ma_q * mb_q;

    always @(*) begin
        ma  = 32'd0;
        mb  = 32'd0;
        mul = 1'b1;
        case (st)
            S_T1:  begin ma = {15'd0, adc_T[19:3]} - {dig_T1[30:0], 1'b0}; mb = dig_T2; end
            S_T2:  begin ma = {16'd0, adc_T[19:4]} - dig_T1; mb = ma; end
            S_T3:  begin ma = var2;            mb = dig_T3; end
            S_P2:  begin ma = sra(var1, 2);    mb = ma; end
            S_P3:  begin ma = sra(sq, 11);     mb = dig_P6; end
            S_P4:  begin ma = var1;            mb = dig_P5; end
            S_P6:  begin ma = dig_P3;          mb = sra(sq, 13); end
            S_P7:  begin ma = dig_P2;          mb = var1; end
            S_P8:  begin ma = 32'd32768 + var1; mb = dig_P1; end
            S_P9:  begin ma = 32'd1048576 - {12'd0, adc_P} - sra(var2, 12); mb = 32'd3125; end
            S_P10: begin ma = {3'd0, p[31:3]}; mb = ma; end
            S_P11: begin ma = dig_P9;          mb = sq; end
            S_P12: begin ma = {2'd0, p[31:2]}; mb = dig_P8; end
            S_FIN: begin ma = t_fine;          mb = 32'd5; end
            default: mul = 1'b0;
        endcase
    end

    // регистры операндов (тракт данных, без сброса)
    always @(posedge clk) begin
        ma_q <= ma;
        mb_q <= mb;
    end

    // ---- делитель: два деления, p / var1 и p / 10 ----
    wire        div_start = (st == S_DIV1) || (st == S_DIV2);
    wire [31:0] div_a     = (st == S_DIV1) ? (p[31] ? p : {p[30:0], 1'b0}) : p;
    wire [31:0] div_b     = (st == S_DIV1) ? var1 : 32'd10;
    wire        div_done;
    wire [31:0] div_q;
    /* verilator lint_off UNUSEDSIGNAL */
    wire        div_busy;   // не нужен: автомат ждёт div_done
    wire [31:0] div_r;      // остаток не нужен
    /* verilator lint_on UNUSEDSIGNAL */

    divu32 u_div (
        .clk(clk), .rst(rst), .start(div_start),
        .dividend(div_a), .divisor(div_b),
        .busy(div_busy), .done(div_done),
        .quotient(div_q), .remainder(div_r)
    );

    wire [31:0] psum = var1 + var2 + dig_P7;

    // ---- автомат ----
    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            st     <= S_IDLE;
            ph     <= 1'b0;
            var1   <= 32'd0;
            var2   <= 32'd0;
            t_fine <= 32'd0;
            sq     <= 32'd0;
            p      <= 32'd0;
            t_out  <= 16'sd0;
            p_pa   <= 32'd0;
            p_dhpa <= 16'd0;
        end else if (mul && !ph) begin
            ph <= 1'b1;               // первый такт шага: операнды -> ma_q/mb_q
        end else begin
            ph <= 1'b0;
            case (st)
                S_IDLE:  if (start) st <= S_T1;
                // температура
                S_T1:    begin var1 <= sra(prod, 11); st <= S_T2; end
                S_T2:    begin var2 <= sra(prod, 12); st <= S_T3; end
                S_T3:    begin var2 <= sra(prod, 14); st <= S_T4; end
                S_T4:    begin t_fine <= var1 + var2; st <= S_P1; end
                // давление
                S_P1:    begin var1 <= sra(t_fine, 1) - 32'd64000; st <= S_P2; end
                S_P2:    begin sq <= prod; st <= S_P3; end
                S_P3:    begin var2 <= prod; st <= S_P4; end
                S_P4:    begin var2 <= var2 + {prod[30:0], 1'b0}; st <= S_P5; end
                S_P5:    begin var2 <= sra(var2, 2) + {dig_P4, 16'd0}; st <= S_P6; end
                S_P6:    begin sq <= sra(prod, 3); st <= S_P7; end
                S_P7:    begin var1 <= sra(sq + sra(prod, 1), 18); st <= S_P8; end
                S_P8:    begin var1 <= sra(prod, 15); st <= S_P9; end
                S_P9:
                    if (var1 == 32'd0) begin
                        p  <= 32'd0;              // защита от деления на 0: p = 0
                        st <= S_DIV2;
                    end else begin
                        p  <= prod;
                        st <= S_DIV1;
                    end
                S_DIV1:  st <= S_DIV1W;
                S_DIV1W:
                    if (div_done) begin
                        // p < 0x80000000: (p<<1)/var1, иначе (p/var1)*2
                        p  <= p[31] ? {div_q[30:0], 1'b0} : div_q;
                        st <= S_P10;
                    end
                S_P10:   begin sq <= {13'd0, prod[31:13]}; st <= S_P11; end
                S_P11:   begin var1 <= sra(prod, 12); st <= S_P12; end
                S_P12:   begin var2 <= sra(prod, 13); st <= S_P13; end
                S_P13:   begin p <= p + sra(psum, 4); st <= S_DIV2; end
                S_DIV2:  st <= S_DIV2W;
                S_DIV2W: if (div_done) st <= S_FIN;
                S_FIN: begin
                    // T = (t_fine*5 + 128) >> 8; младшие 16 бит: prod[23:8] + перенос prod[7]
                    t_out  <= prod[23:8] + {15'd0, prod[7]};
                    p_pa   <= p;
                    p_dhpa <= (div_q[31:16] != 16'd0) ? 16'hFFFF : div_q[15:0];
                    done   <= 1'b1;
                    st     <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
