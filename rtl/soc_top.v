// Верхний уровень системы на Tang Nano 9K:
// ядро RISC16 + память + шина + периферия + загрузчик прошивки по UART.
module soc_top #(
    parameter CLK_HZ   = 27_000_000,
    parameter BAUD     = 115200,
    parameter I2C_HZ   = 100_000,
    parameter MS_DIV   = CLK_HZ / 1000,     // в симуляции можно ускорить «миллисекунды»
    parameter FW_FILE  = "fw.hex",          // прошивка по умолчанию (выход ассемблера)
    parameter SIM_FAST = 0,                 // 1 — укоротить задержки экрана для симуляции
    parameter LCD_ROT180 = 0                // 1 — повернуть изображение на экране на 180°
) (
    input  wire       clk,                  // 27 МГц
    input  wire       btn_user_n,           // кнопка S2, вывод 3 (0 = нажата)
    output wire       uart_tx,
    input  wire       uart_rx,
    inout  wire       i2c_sda,
    inout  wire       i2c_scl,
    output wire [5:0] led,                  // активный уровень 0
    output wire       lcd_clk,
    output wire       lcd_data,
    output wire       lcd_cs,
    output wire       lcd_rs,
    output wire       lcd_resetn,
    output wire       load_out,
    output wire       load_pwm
);
    // ---------------------------------------------------------------- сброс
    // Сброс при включении (счётчик). Кнопки сброса нет: вторая кнопка платы (S1, вывод 4)
    // подключена к служебному выводу JTAGSEL_N. Перезапуск — переподключением USB или
    // кадрами BOOT_BEGIN + BOOT_END. Загрузчик дополнительно держит в сбросе ядро.
    reg [7:0] por_cnt = 8'd0;
    reg       rst_sys = 1'b1;
    reg       rst_cpu = 1'b1;
    wire      cpu_hold;

    always @(posedge clk) begin
        if (por_cnt != 8'hFF)
            por_cnt <= por_cnt + 1'b1;
        rst_sys <= (por_cnt != 8'hFF);
        rst_cpu <= rst_sys | cpu_hold;
    end

    // ---------------------------------------------------------------- приёмник UART и загрузчик
    wire [7:0] rx_data;
    wire       rx_valid;

    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_uart_rx (
        .clk(clk), .rst(rst_sys), .rx(uart_rx),
        .data(rx_data), .valid(rx_valid), .frame_err()
    );

    wire [10:0] imem_waddr;
    wire [15:0] imem_wdata;
    wire        imem_we;
    wire [1:0]  boot_state;

    uart_loader #(.CLK_HZ(CLK_HZ), .IMEM_AW(11)) u_loader (
        .clk(clk), .rst(rst_sys),
        .rx_data(rx_data), .rx_valid(rx_valid),
        .cpu_hold(cpu_hold),
        .imem_waddr(imem_waddr), .imem_wdata(imem_wdata), .imem_we(imem_we),
        .boot_error(), .state(boot_state)
    );

    // ---------------------------------------------------------------- ядро и память команд
    wire [10:0] imem_raddr;
    wire [15:0] imem_rdata;
    wire [15:0] bus_addr, bus_wdata;
    reg  [15:0] bus_rdata;
    wire        bus_we, bus_re;

    cpu_risc16 #(.IMEM_AW(11)) u_cpu (
        .clk(clk), .rst(rst_cpu),
        .imem_addr(imem_raddr), .imem_data(imem_rdata),
        .bus_addr(bus_addr), .bus_wdata(bus_wdata),
        .bus_we(bus_we), .bus_re(bus_re), .bus_rdata(bus_rdata),
        .halted()
    );

    imem #(.AW(11), .INIT_FILE(FW_FILE)) u_imem (
        .clk(clk), .raddr(imem_raddr), .rdata(imem_rdata),
        .we(imem_we), .waddr(imem_waddr), .wdata(imem_wdata)
    );

    // ---------------------------------------------------------------- дешифратор адреса
    localparam D_SYS = 4'd0, D_UART = 4'd1, D_I2C = 4'd2, D_COMP = 4'd3,
               D_CRC = 4'd4, D_LOAD = 4'd5, D_LCD = 4'd6;

    wire       is_dev = bus_addr[15];
    wire [3:0] dev    = bus_addr[11:8];
    wire [7:0] reg_a  = bus_addr[7:0];

    wire sel_ram  = ~is_dev;
    wire sel_sys  = is_dev && dev == D_SYS;
    wire sel_uart = is_dev && dev == D_UART;
    wire sel_i2c  = is_dev && dev == D_I2C;
    wire sel_comp = is_dev && dev == D_COMP;
    wire sel_crc  = is_dev && dev == D_CRC;
    wire sel_load = is_dev && dev == D_LOAD;
    wire sel_lcd  = is_dev && dev == D_LCD;

    // Кого читали в прошлом такте — оттуда и берём данные
    reg       rd_ram = 1'b0;
    reg [3:0] rd_dev = 4'd0;
    always @(posedge clk) begin
        if (bus_re) begin
            rd_ram <= sel_ram;
            rd_dev <= dev;
        end
    end

    wire [15:0] rd_ram_q, rd_sys, rd_uart, rd_i2c, rd_comp, rd_crc, rd_load, rd_lcd;

    always @* begin
        if (rd_ram)
            bus_rdata = rd_ram_q;
        else case (rd_dev)
            D_SYS:   bus_rdata = rd_sys;
            D_UART:  bus_rdata = rd_uart;
            D_I2C:   bus_rdata = rd_i2c;
            D_COMP:  bus_rdata = rd_comp;
            D_CRC:   bus_rdata = rd_crc;
            D_LOAD:  bus_rdata = rd_load;
            D_LCD:   bus_rdata = rd_lcd;
            default: bus_rdata = 16'h0000;
        endcase
    end

    // ---------------------------------------------------------------- устройства на шине
    dram #(.AW(10)) u_ram (
        .clk(clk), .sel(sel_ram), .addr(bus_addr[9:0]), .we(bus_we),
        .wdata(bus_wdata), .rdata(rd_ram_q)
    );

    wire [3:0] sys_led;
    sys_periph #(.CLK_HZ(CLK_HZ), .MS_DIV(MS_DIV)) u_sys (
        .clk(clk), .rst(rst_cpu), .sel(sel_sys), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_sys), .btn_n(btn_user_n), .led(sys_led)
    );

    uart_periph #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .FIFO_DEPTH(32)) u_uart (
        .clk(clk), .rst(rst_cpu), .sel(sel_uart), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_uart),
        .rx_data(rx_data), .rx_valid(rx_valid), .tx(uart_tx)
    );

    // I2C сбрасывается только общим сбросом: если загрузчик остановит ядро посреди обмена,
    // текущая байтовая операция завершится корректно, а новая прошивка начнёт с повторного START.
    wire scl_oe, sda_oe;
    i2c_periph #(.CLK_HZ(CLK_HZ), .I2C_HZ(I2C_HZ)) u_i2c (
        .clk(clk), .rst(rst_sys), .sel(sel_i2c), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_i2c),
        .scl_oe(scl_oe), .sda_oe(sda_oe), .scl_in(i2c_scl), .sda_in(i2c_sda)
    );
    // Открытый сток: линию только прижимаем к 0, единицу даёт подтяжка
    assign i2c_scl = scl_oe ? 1'b0 : 1'bz;
    assign i2c_sda = sda_oe ? 1'b0 : 1'bz;

    bmp280_comp_periph u_comp (
        .clk(clk), .rst(rst_cpu), .sel(sel_comp), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_comp)
    );

    crc8_periph u_crc (
        .clk(clk), .rst(rst_cpu), .sel(sel_crc), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_crc)
    );

    wire load_on_w, load_pwm_w;
    load_periph #(.CLK_HZ(CLK_HZ)) u_load (
        .clk(clk), .rst(rst_cpu), .sel(sel_load), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_load), .load_on(load_on_w), .load_pwm(load_pwm_w)
    );
    assign load_out = load_on_w;
    assign load_pwm = load_pwm_w;

    // Экран сбрасывается только общим сбросом: во время загрузки прошивки изображение остаётся
    lcd_periph #(.CLK_HZ(CLK_HZ), .SIM_FAST(SIM_FAST), .ROT180(LCD_ROT180)) u_lcd (
        .clk(clk), .rst(rst_sys), .sel(sel_lcd), .addr(reg_a), .we(bus_we), .re(bus_re),
        .wdata(bus_wdata), .rdata(rd_lcd),
        .lcd_clk(lcd_clk), .lcd_data(lcd_data), .lcd_cs(lcd_cs),
        .lcd_rs(lcd_rs), .lcd_resetn(lcd_resetn)
    );

    // ---------------------------------------------------------------- светодиоды
    // led[3:0]: прошивка; во время загрузки — индикация загрузчика (0110 — идёт загрузка, 1001 — ошибка)
    reg [3:0] led_low;
    always @* begin
        case (boot_state)
            2'd1:    led_low = 4'b0110;
            2'd2:    led_low = 4'b1001;
            default: led_low = sys_led;
        endcase
    end
    assign led = ~{load_pwm_w, load_on_w, led_low};
endmodule
