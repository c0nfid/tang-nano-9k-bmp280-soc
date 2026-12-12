// Устройство «Текстовый буфер экрана» (0x86xx).
// Запись: addr = row*32 + col, wdata[7:0] — ASCII, [8] — инверсия, [9] — красный.
// Чтение регистров не предусмотрено (rdata = 0).
// Буфер 256 x 10 бит — двухпортовое ОЗУ: шина пишет, контроллер экрана читает.
module lcd_periph #(
    parameter CLK_HZ   = 27_000_000,
    parameter SIM_FAST = 0,          // 1 — короткие задержки инициализации (моделирование)
    parameter ROT180   = 0           // 1 — повернуть изображение на 180°
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [15:0] wdata,        // используются только [9:0]
    /* verilator lint_on UNUSEDSIGNAL */
    output reg  [15:0] rdata,
    output wire        lcd_clk,
    output wire        lcd_data,
    output wire        lcd_cs,
    output wire        lcd_rs,
    output wire        lcd_resetn
);
    // Текстовый буфер
    reg  [9:0] tram [0:255];
    reg  [9:0] tram_q;
    wire [7:0] raddr;

    // Начальное содержимое — пробелы (инициализация памяти, не логика;
    // коды вне 0x20-0x7E всё равно выводятся пустыми)
    integer i;
    initial for (i = 0; i < 256; i = i + 1) tram[i] = 10'h020;

    always @(posedge clk) begin
        if (sel && we)
            tram[addr] <= wdata[9:0];
        tram_q <= tram[raddr];
    end

    // Чтение шины: регистров для чтения нет — всегда 0
    always @(posedge clk) begin
        if (rst)
            rdata <= 16'h0000;
        else if (sel && re)
            rdata <= 16'h0000;
    end

    st7789_text #(
        .CLK_HZ   (CLK_HZ),
        .SIM_FAST (SIM_FAST),
        .ROT180   (ROT180)
    ) u_lcd (
        .clk        (clk),
        .rst        (rst),
        .text_addr  (raddr),
        .text_data  (tram_q),
        .lcd_clk    (lcd_clk),
        .lcd_data   (lcd_data),
        .lcd_cs     (lcd_cs),
        .lcd_rs     (lcd_rs),
        .lcd_resetn (lcd_resetn)
    );
endmodule
