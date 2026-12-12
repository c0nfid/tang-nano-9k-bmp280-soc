// Периферия «вычислитель компенсации BMP280» на шине ядра (база 0x8300).
//   0x00–0x17 CALIB[i] W  байт калибровки (регистр датчика 0x88 + i)
//   0x18–0x1D RAW[j]   W  байт измерения (регистр датчика 0xF7 + j)
//   0x1E      CTRL     W  [0] = 1 -> запуск расчёта
//   0x1F      STATUS   R  [0] BUSY, [1] DONE
//   0x20      T        R  температура, 0,01 °C, знаковое
//   0x21/0x22 P_HI/P_LO R давление, Па, [31:16] / [15:0]
//   0x23      P_DHPA   R  давление, 0,1 гПа
// Регистры только для записи читаются как 0. CALIB/RAW нельзя менять во время BUSY:
// вычислитель читает их в процессе расчёта.
module bmp280_comp_periph (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [15:0] wdata,     // все регистры записи — байтовые, [15:8] не используются
    /* verilator lint_on UNUSEDSIGNAL */
    output reg  [15:0] rdata
);
    reg [191:0] calib;    // байт i в битах [8i+7:8i]
    /* verilator lint_off UNUSEDSIGNAL */
    reg [47:0]  raw;      // байт j в битах [8j+7:8j]; младшие тетради xlsb не нужны
    /* verilator lint_on UNUSEDSIGNAL */
    reg         done_flag;

    wire wr = sel & we;
    wire rd = sel & re;

    // запуск: запись в CTRL с битом 0; вычислитель видит его по тому же фронту,
    // поэтому BUSY = 1 уже в следующем такте
    wire start = wr && (addr == 8'h1E) && wdata[0];

    // raw: 0 press_msb, 1 press_lsb, 2 press_xlsb, 3 temp_msb, 4 temp_lsb, 5 temp_xlsb
    wire [19:0] adc_P = {raw[7:0],   raw[15:8],  raw[23:20]};
    wire [19:0] adc_T = {raw[31:24], raw[39:32], raw[47:44]};

    wire               busy, done;
    wire signed [15:0] t_out;
    wire [31:0]        p_pa;
    wire [15:0]        p_dhpa;

    bmp280_comp u_comp (
        .clk(clk), .rst(rst), .start(start), .calib(calib),
        .adc_T(adc_T), .adc_P(adc_P),
        .busy(busy), .done(done),
        .t_out(t_out), .p_pa(p_pa), .p_dhpa(p_dhpa)
    );

    // запись CALIB (0x00–0x17) и RAW (0x18–0x1D): у каждого байта свой строб
    integer i;
    always @(posedge clk) begin
        if (rst) begin
            calib <= 192'd0;
            raw   <= 48'd0;
        end else if (wr) begin
            for (i = 0; i < 24; i = i + 1)
                if (addr == i[7:0]) calib[8*i +: 8] <= wdata[7:0];
            for (i = 0; i < 6; i = i + 1)
                if (addr == 8'h18 + i[7:0]) raw[8*i +: 8] <= wdata[7:0];
        end
    end

    // DONE: ставится по done вычислителя, сбрасывается при запуске (запуск важнее)
    always @(posedge clk) begin
        if (rst)        done_flag <= 1'b0;
        else if (start) done_flag <= 1'b0;
        else if (done)  done_flag <= 1'b1;
    end

    // чтение; в такте done флаг ещё не выставлен, поэтому DONE = done_flag | done
    always @(posedge clk) begin
        if (rst)
            rdata <= 16'd0;
        else if (rd) begin
            case (addr)
                8'h1F:   rdata <= {14'd0, done_flag | done, busy};
                8'h20:   rdata <= t_out;
                8'h21:   rdata <= p_pa[31:16];
                8'h22:   rdata <= p_pa[15:0];
                8'h23:   rdata <= p_dhpa;
                default: rdata <= 16'd0;
            endcase
        end
    end
endmodule
