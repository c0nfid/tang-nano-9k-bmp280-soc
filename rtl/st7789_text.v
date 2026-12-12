// Контроллер экрана ST7789 1.14" (135x240) в текстовом режиме 30x8 символов 8x16.
// Сам выполняет сброс и инициализацию, затем бесконечно передаёт кадры,
// формируя пиксели «на лету» из текстового буфера (без кадрового буфера).
//
// Последовательность инициализации, тайминг SPI и окно 240x135 взяты из
// официального примера Sipeed TangNano-9K-example/spi_lcd/src/top.v:
//  - сброс 100 мс, пауза 200 мс, SLPOUT (0x11), пауза 120 мс, затем таблица команд;
//  - MADCTL = 0x70 (MV=1: строки по 240 пикселей, альбомная ориентация), RGB565;
//  - окно: столбцы 40..279 (CASET), строки 53..187 (RASET);
//  - SCL = ~clk (27 МГц), данные меняются по фронту clk, экран читает по фронту SCL.
// Отличие от примера: CS держится в 1 два такта между посылками (в примере — один),
// чтобы выполнить требование ST7789 к длительности CS=1 (не менее 40 нс).
module st7789_text #(
    parameter CLK_HZ   = 27_000_000,
    parameter SIM_FAST = 0,          // 1 — задержки короче в 1000 раз (для моделирования)
    parameter ROT180   = 0           // 1 — повернуть изображение на 180°
) (
    input  wire       clk,
    input  wire       rst,
    output wire [7:0] text_addr,     // адрес ячейки текстового буфера (row*32+col)
    input  wire [9:0] text_data,     // ячейка, читается синхронно (через 1 такт)
    output wire       lcd_clk,
    output wire       lcd_data,
    output wire       lcd_cs,
    output wire       lcd_rs,
    output wire       lcd_resetn
);
    // Задержки в тактах
    localparam DIV    = SIM_FAST ? 1000 : 1;
    /* verilator lint_off WIDTHTRUNC */
    localparam [23:0] T_RST  = CLK_HZ / 10 / DIV;           // 100 мс — сброс
    localparam [23:0] T_PREP = CLK_HZ / 5 / DIV;            // 200 мс — после сброса
    localparam [23:0] T_SLP  = CLK_HZ / 1000 * 120 / DIV;   // 120 мс — после SLPOUT
    /* verilator lint_on WIDTHTRUNC */

    localparam [7:0] W = 8'd240, H = 8'd135;   // размер окна (альбомная ориентация)
    localparam [7:0] TOP = 8'd3;               // текст 240x128 по центру по вертикали

    localparam LAST_CMD  = 7'd70;    // последний элемент таблицы (RAMWR)
    localparam FRAME_CMD = 7'd60;    // с него каждый кадр: CASET, RASET, RAMWR

    // Таблица команд: [8] = D/C (0 — команда, 1 — данные).
    // Элемент 0 — SLPOUT, 1..70 — init_cmd[0..69] из примера Sipeed без изменений.
    function [8:0] init_word;
        input [6:0] i;
        case (i)
            7'd0:  init_word = 9'h011;   // SLPOUT
            7'd1:  init_word = 9'h036;   // MADCTL
            7'd2:  init_word = 9'h170;
            7'd3:  init_word = 9'h03A;   // COLMOD
            7'd4:  init_word = 9'h105;   // 16 бит/пиксель
            7'd5:  init_word = 9'h0B2;   // PORCTRL
            7'd6:  init_word = 9'h10C;
            7'd7:  init_word = 9'h10C;
            7'd8:  init_word = 9'h100;
            7'd9:  init_word = 9'h133;
            7'd10: init_word = 9'h133;
            7'd11: init_word = 9'h0B7;   // GCTRL
            7'd12: init_word = 9'h135;
            7'd13: init_word = 9'h0BB;   // VCOMS
            7'd14: init_word = 9'h119;
            7'd15: init_word = 9'h0C0;   // LCMCTRL
            7'd16: init_word = 9'h12C;
            7'd17: init_word = 9'h0C2;   // VDVVRHEN
            7'd18: init_word = 9'h101;
            7'd19: init_word = 9'h0C3;   // VRHS
            7'd20: init_word = 9'h112;
            7'd21: init_word = 9'h0C4;   // VDVS
            7'd22: init_word = 9'h120;
            7'd23: init_word = 9'h0C6;   // FRCTRL2
            7'd24: init_word = 9'h10F;
            7'd25: init_word = 9'h0D0;   // PWCTRL1
            7'd26: init_word = 9'h1A4;
            7'd27: init_word = 9'h1A1;
            7'd28: init_word = 9'h0E0;   // PVGAMCTRL
            7'd29: init_word = 9'h1D0;
            7'd30: init_word = 9'h104;
            7'd31: init_word = 9'h10D;
            7'd32: init_word = 9'h111;
            7'd33: init_word = 9'h113;
            7'd34: init_word = 9'h12B;
            7'd35: init_word = 9'h13F;
            7'd36: init_word = 9'h154;
            7'd37: init_word = 9'h14C;
            7'd38: init_word = 9'h118;
            7'd39: init_word = 9'h10D;
            7'd40: init_word = 9'h10B;
            7'd41: init_word = 9'h11F;
            7'd42: init_word = 9'h123;
            7'd43: init_word = 9'h0E1;   // NVGAMCTRL
            7'd44: init_word = 9'h1D0;
            7'd45: init_word = 9'h104;
            7'd46: init_word = 9'h10C;
            7'd47: init_word = 9'h111;
            7'd48: init_word = 9'h113;
            7'd49: init_word = 9'h12C;
            7'd50: init_word = 9'h13F;
            7'd51: init_word = 9'h144;
            7'd52: init_word = 9'h151;
            7'd53: init_word = 9'h12F;
            7'd54: init_word = 9'h11F;
            7'd55: init_word = 9'h11F;
            7'd56: init_word = 9'h120;
            7'd57: init_word = 9'h123;
            7'd58: init_word = 9'h021;   // INVON
            7'd59: init_word = 9'h029;   // DISPON
            7'd60: init_word = 9'h02A;   // CASET 40..279
            7'd61: init_word = 9'h100;
            7'd62: init_word = 9'h128;
            7'd63: init_word = 9'h101;
            7'd64: init_word = 9'h117;
            7'd65: init_word = 9'h02B;   // RASET 53..187
            7'd66: init_word = 9'h100;
            7'd67: init_word = 9'h135;
            7'd68: init_word = 9'h100;
            7'd69: init_word = 9'h1BB;
            7'd70: init_word = 9'h02C;   // RAMWR
            default: init_word = 9'h000;
        endcase
    endfunction

    localparam S_RST = 3'd0, S_PREP = 3'd1, S_CMD = 3'd2, S_SLP = 3'd3, S_PIX = 3'd4;

    reg [2:0]  state;
    reg [23:0] dly;          // счётчик задержек
    reg [6:0]  idx;          // номер элемента таблицы
    reg [7:0]  px, py;       // координаты пикселя, который передаётся следующим

    // Передатчик SPI: sh[15] на линии, bcnt — сколько тактов осталось
    reg [15:0] sh;
    reg [4:0]  bcnt;
    reg        cs_r, dc_r, rstn_r;

    assign lcd_clk    = ~clk;
    assign lcd_data   = sh[15];
    assign lcd_cs     = cs_r;
    assign lcd_rs     = dc_r;
    assign lcd_resetn = rstn_r;

    // ---------------- Генератор пикселя ----------------
    // Координаты в системе текста (с учётом поворота на 180°)
    wire [7:0] tx  = ROT180 ? (8'd239 - px) : px;
    wire [7:0] ty  = ROT180 ? (8'd134 - py) : py;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [7:0] tyr = ty - TOP;                       // строка внутри текстовой области ([0] не нужен — x2)
    /* verilator lint_on UNUSEDSIGNAL */
    wire       in_text = (ty >= TOP) && (ty < TOP + 8'd128);

    // Такт 1: адрес ячейки -> text_data; такт 2: адрес глифа -> glyph.
    // Координаты меняются раз в 18 тактов (время передачи пикселя),
    // поэтому к моменту загрузки в передатчик пиксель уже готов.
    assign text_addr = {tyr[6:4], tx[7:3]};

    wire [7:0] code  = text_data[7:0];
    wire       printable = (code >= 8'h20) && (code <= 8'h7E);
    wire [7:0] glyph;

    font_rom u_font (
        .clk  (clk),
        .addr ({printable ? code[6:0] : 7'h00, tyr[3:1]}),   // строка шрифта x2 по вертикали
        .data (glyph)
    );

    wire [15:0] fg    = text_data[9] ? 16'hF800 : 16'hFFFF;   // красный / белый
    wire        dot   = glyph[tx[2:0]] ^ text_data[8];        // бит 0 — левый пиксель; [8] — инверсия
    wire [15:0] pixel = (in_text && dot) ? fg : 16'h0000;

    // ---------------- Автомат ----------------
    wire [8:0] iw = init_word(idx);

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_RST;
            dly    <= 24'd0;
            idx    <= 7'd0;
            px     <= 8'd0;
            py     <= 8'd0;
            sh     <= 16'hFFFF;
            bcnt   <= 5'd0;
            cs_r   <= 1'b1;
            dc_r   <= 1'b1;
            rstn_r <= 1'b0;
        end else begin
            // передатчик: сдвиг, по окончании CS=1 на 2 такта
            sh <= {sh[14:0], 1'b1};
            if (bcnt != 5'd0) bcnt <= bcnt - 5'd1;
            if (bcnt == 5'd2) cs_r <= 1'b1;

            case (state)
                S_RST: begin                     // сброс экрана 100 мс
                    rstn_r <= 1'b0;
                    if (dly == T_RST - 24'd1) begin
                        dly <= 24'd0; rstn_r <= 1'b1; state <= S_PREP;
                    end else
                        dly <= dly + 24'd1;
                end
                S_PREP: begin                    // пауза 200 мс
                    if (dly == T_PREP - 24'd1) begin
                        dly <= 24'd0; state <= S_CMD;
                    end else
                        dly <= dly + 24'd1;
                end
                S_CMD: begin                     // очередной байт таблицы
                    if (bcnt == 5'd0) begin
                        cs_r <= 1'b0;
                        dc_r <= iw[8];
                        sh   <= {iw[7:0], 8'hFF};
                        bcnt <= 5'd9;            // 8 бит + 2 такта CS=1 - 1
                        idx  <= idx + 7'd1;
                        if (idx == 7'd0)
                            state <= S_SLP;
                        else if (idx == LAST_CMD)
                            state <= S_PIX;
                    end
                end
                S_SLP: begin                     // пауза 120 мс после SLPOUT
                    if (dly == T_SLP - 24'd1) begin
                        dly <= 24'd0; state <= S_CMD;
                    end else
                        dly <= dly + 24'd1;
                end
                S_PIX: begin                     // пиксель RGB565, 16 бит за одно опускание CS
                    if (bcnt == 5'd0) begin
                        cs_r <= 1'b0;
                        dc_r <= 1'b1;
                        sh   <= pixel;
                        bcnt <= 5'd17;
                        if (px == W - 8'd1) begin
                            px <= 8'd0;
                            if (py == H - 8'd1) begin   // кадр передан — заново окно и RAMWR
                                py    <= 8'd0;
                                idx   <= FRAME_CMD;
                                state <= S_CMD;
                            end else
                                py <= py + 8'd1;
                        end else
                            px <= px + 8'd1;
                    end
                end
                default: state <= S_RST;
            endcase
        end
    end
endmodule
