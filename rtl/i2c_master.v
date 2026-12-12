// Ведущий I2C: одна байтовая операция за команду.
// Команды: 1 START (при захваченной шине — повторный START), 2 STOP,
// 3 WRITE (ACK ведомого -> nack), 4 READ + ACK, 5 READ + NACK.
// Линии только open-drain: *_oe = 1 — тянуть линию к 0, 0 — отпустить.
// Бит: SCL=0 (четверть) -> установка SDA, SCL=0 (четверть) -> отпускание SCL,
// ожидание реальной 1 (растяжение ведомым) -> SCL=1 две четверти (выборка SDA
// в середине) -> SCL=0. Между командами захваченная шина держит SCL=0.
module i2c_master #(
    parameter CLK_HZ = 27_000_000,
    parameter I2C_HZ = 100_000
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [2:0] cmd,
    input  wire [7:0] wdata,      // байт для WRITE
    input  wire       cmd_valid,  // строб 1 такт, при busy игнорируется
    output wire       busy,
    output reg        nack,       // 1 — на последний WRITE нет подтверждения
    output reg  [7:0] rdata,      // байт последнего READ
    output wire       scl_oe,     // 1 — тянуть SCL к 0
    output wire       sda_oe,     // 1 — тянуть SDA к 0
    input  wire       scl_in,
    input  wire       sda_in
);
    // Четверть периода SCL в тактах (с округлением вверх, чтобы не превысить I2C_HZ).
    // 27 МГц / 100 кГц: 68 тактов, SCL=0 и SCL=1 ~5 мкс (tLOW >= 4,7, tHIGH >= 4,0 мкс).
    localparam integer Q  = (CLK_HZ + 4 * I2C_HZ - 1) / (4 * I2C_HZ);
    localparam integer TW = $clog2(2 * Q);
    localparam integer Q1 = Q - 1;
    localparam integer Q2 = 2 * Q - 1;
    localparam [TW-1:0] T1 = Q1[TW-1:0];  // одна четверть
    localparam [TW-1:0] T2 = Q2[TW-1:0];  // две четверти
    // Предельное ожидание отпускания SCL ~1 мс, затем шина освобождается с NACK
    localparam integer TMO = CLK_HZ / 1000;
    localparam integer OW  = $clog2(TMO + 1);
    localparam [OW-1:0] TMO_C = TMO[OW-1:0];

    localparam [2:0] C_START = 3'd1, C_STOP = 3'd2, C_WRITE = 3'd3,
                     C_RD_ACK = 3'd4, C_RD_NACK = 3'd5;

    localparam [3:0] S_IDLE = 4'd0,
                     S_STA1 = 4'd1,   // SCL=0: отпустить SDA
                     S_STA2 = 4'd2,   // отпустить SCL, ждать 1 (tSU;STA)
                     S_STA3 = 4'd3,   // SDA=0 при SCL=1 — START (tHD;STA)
                     S_STA4 = 4'd4,   // SCL=0
                     S_STO1 = 4'd5,   // SCL=0: SDA=0
                     S_STO2 = 4'd6,   // отпустить SCL, ждать 1 (tSU;STO)
                     S_STO3 = 4'd7,   // отпустить SDA при SCL=1 — STOP (tBUF)
                     S_BITL = 4'd8,   // SCL=0, выставить бит на SDA
                     S_BITH = 4'd9,   // SCL=1, выборка SDA
                     S_BITF = 4'd10;  // SCL=0, удержание данных

    // Синхронизация входов линий (2 триггера)
    reg [1:0] scl_sync, sda_sync;
    always @(posedge clk) begin
        if (rst) begin
            scl_sync <= 2'b11;
            sda_sync <= 2'b11;
        end else begin
            scl_sync <= {scl_sync[0], scl_in};
            sda_sync <= {sda_sync[0], sda_in};
        end
    end
    wire scl_s = scl_sync[1];
    wire sda_s = sda_sync[1];

    reg [3:0]    state;
    reg [TW-1:0] tmr;     // таймер этапа
    reg [OW-1:0] tmo;     // счётчик ожидания SCL=1
    reg [3:0]    bitn;    // номер бита 0..8 (8 — ACK)
    reg [7:0]    sh;      // сдвиговый регистр
    reg          rd;      // текущий байт — чтение
    reg          ack;     // после чтения ответить ACK
    reg          held;    // шина захвачена (был START, не было STOP)
    reg          scl_r, sda_r;

    assign busy   = (state != S_IDLE);
    assign scl_oe = scl_r;
    assign sda_oe = sda_r;

    // Ждём, пока SCL реально станет 1 (растяжение ведомым)
    wire wait_scl = ((state == S_STA2) || (state == S_STO2) || (state == S_BITH)) && !scl_s;

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            tmr   <= {TW{1'b0}};
            tmo   <= {OW{1'b0}};
            bitn  <= 4'd0;
            sh    <= 8'h00;
            rd    <= 1'b0;
            ack   <= 1'b0;
            held  <= 1'b0;
            scl_r <= 1'b0;
            sda_r <= 1'b0;
            nack  <= 1'b0;
            rdata <= 8'h00;
        end else begin
            // Таймер этапа: стоит при ожидании SCL=1, иначе считает до 0
            if (wait_scl)
                tmr <= T2;
            else if (tmr != {TW{1'b0}})
                tmr <= tmr - 1'b1;
            tmo <= wait_scl ? tmo + 1'b1 : {OW{1'b0}};

            case (state)
            S_IDLE:
                if (cmd_valid) begin
                    case (cmd)
                    C_START: begin
                        sda_r <= 1'b0;          // SDA=1 (при повторном START SCL=0)
                        tmr   <= T1;
                        state <= S_STA1;
                    end
                    C_STOP:
                        if (held) begin
                            sda_r <= 1'b1;      // SDA=0 при SCL=0
                            tmr   <= T1;
                            state <= S_STO1;
                        end
                    C_WRITE, C_RD_ACK, C_RD_NACK:
                        if (held) begin
                            sh    <= wdata;
                            rd    <= (cmd != C_WRITE);
                            ack   <= (cmd == C_RD_ACK);
                            bitn  <= 4'd0;
                            tmr   <= T1;
                            state <= S_BITL;
                        end else if (cmd == C_WRITE)
                            nack  <= 1'b1;      // без START: подтверждения нет
                        else
                            rdata <= 8'hFF;     // без START: «пустая» шина
                    default: ;                  // неизвестная команда — игнорировать
                    endcase
                end
            S_STA1:
                if (tmr == {TW{1'b0}}) begin
                    scl_r <= 1'b0;
                    tmr   <= T2;
                    state <= S_STA2;
                end
            S_STA2:
                if (scl_s && tmr == {TW{1'b0}}) begin
                    sda_r <= 1'b1;
                    tmr   <= T2;
                    state <= S_STA3;
                end
            S_STA3:
                if (tmr == {TW{1'b0}}) begin
                    scl_r <= 1'b1;
                    tmr   <= T1;
                    state <= S_STA4;
                end
            S_STA4:
                if (tmr == {TW{1'b0}}) begin
                    held  <= 1'b1;
                    state <= S_IDLE;
                end
            S_STO1:
                if (tmr == {TW{1'b0}}) begin
                    scl_r <= 1'b0;
                    tmr   <= T2;
                    state <= S_STO2;
                end
            S_STO2:
                if (scl_s && tmr == {TW{1'b0}}) begin
                    sda_r <= 1'b0;
                    tmr   <= T2;
                    state <= S_STO3;
                end
            S_STO3:
                if (tmr == {TW{1'b0}}) begin
                    held  <= 1'b0;
                    state <= S_IDLE;
                end
            S_BITL: begin
                // SDA меняется только при SCL=0: данные WRITE, ACK/NACK после READ
                sda_r <= (bitn == 4'd8) ? (rd & ack) : (~rd & ~sh[7]);
                if (tmr == {TW{1'b0}}) begin
                    scl_r <= 1'b0;
                    tmr   <= T2;
                    state <= S_BITH;
                end
            end
            S_BITH: begin
                if (scl_s && tmr == T1) begin   // середина SCL=1
                    if (bitn != 4'd8)
                        sh <= {sh[6:0], sda_s};
                    else if (!rd)
                        nack <= sda_s;
                end
                if (scl_s && tmr == {TW{1'b0}}) begin
                    scl_r <= 1'b1;
                    tmr   <= T1;
                    state <= S_BITF;
                end
            end
            S_BITF:
                if (tmr == {TW{1'b0}}) begin
                    if (bitn == 4'd8) begin
                        if (rd)
                            rdata <= sh;
                        state <= S_IDLE;
                    end else begin
                        bitn  <= bitn + 1'b1;
                        tmr   <= T1;
                        state <= S_BITL;
                    end
                end
            default:
                state <= S_IDLE;
            endcase

            // SCL удерживается в 0 дольше ~1 мс: отпустить шину, сообщить NACK
            if (tmo == TMO_C) begin
                scl_r <= 1'b0;
                sda_r <= 1'b0;
                held  <= 1'b0;
                nack  <= 1'b1;
                state <= S_IDLE;
            end
        end
    end
endmodule
